#!/bin/bash
# alta-cliente.sh - Alta de un cliente en la Agencia Villar
# Uso: sudo ./scripts/alta-cliente.sh <nombre>

set -Eeuo pipefail

# ---------- Configuración ----------
DOMINIO="agenciaVillar.lan"
BASE="dc=agenciaVillar,dc=lan"
OU_CLIENTES="ou=clientes,$BASE"
ADMIN_DN="cn=admin,$BASE"
GID_CLIENTES=5000
UID_INICIAL=10001
ZONA="/etc/bind/agenciaVillar.lan.db"
HOSTING="/srv/hosting"
SITES="/etc/apache2/sites-available"
PLANTILLA_VHOST="$(dirname "$0")/../apache/plantilla-vhost.conf"
RESERVADOS="srv ns1 ftp www"
FALLO_SIMULADO="${FALLO_SIMULADO:-}"   # solo para pruebas: dns, ldap, carpeta o apache

error() { echo "ERROR: $*" >&2; exit 1; }

# ---------- 1. Comprobaciones (aquí no se cambia nada) ----------
[[ $EUID -eq 0 ]] || error "Hay que ejecutarlo como root: sudo $0 <nombre>"
[[ $# -eq 1 ]]    || error "Uso: sudo $0 <nombre>"
CLIENTE="$1"

if [[ ! "$CLIENTE" =~ ^[a-z][a-z0-9]{2,19}$ ]]; then
  error "Nombre no válido: '$CLIENTE'. Solo minúsculas y números, empezando por letra, de 3 a 20 caracteres."
fi

for r in $RESERVADOS; do
  [[ "$CLIENTE" != "$r" ]] || error "'$CLIENTE' es un nombre reservado."
done

if ldapsearch -Y EXTERNAL -H ldapi:/// -LLL -b "$OU_CLIENTES" "(uid=$CLIENTE)" dn 2>/dev/null | grep -q '^dn:'; then
  error "El cliente '$CLIENTE' ya existe en LDAP."
fi
if grep -qE "^${CLIENTE}[[:space:]]" "$ZONA"; then
  error "Ya existe un registro '$CLIENTE' en la zona DNS."
fi
[[ ! -e "$HOSTING/$CLIENTE" ]]       || error "Ya existe la carpeta $HOSTING/$CLIENTE."
[[ ! -e "$SITES/$CLIENTE.conf" ]]    || error "Ya existe el sitio de Apache $CLIENTE.conf."
[[ -f "$PLANTILLA_VHOST" ]]          || error "No encuentro la plantilla $PLANTILLA_VHOST."

SERIAL_ACTUAL=$(grep -oE '[0-9]{10}[[:space:]]*;[[:space:]]*serial' "$ZONA" | grep -oE '^[0-9]{10}') \
  || error "No encuentro un serial válido en $ZONA."

echo "Comprobaciones superadas para '$CLIENTE' (serial actual: $SERIAL_ACTUAL)."

# ---------- 2. UID, contraseña y credenciales del admin (tampoco se cambia nada) ----------
ULTIMO_UID=$(ldapsearch -Y EXTERNAL -H ldapi:/// -LLL -b "$OU_CLIENTES" "(objectClass=posixAccount)" uidNumber 2>/dev/null \
  | awk '/^uidNumber:/ {print $2}' | sort -n | tail -n 1)
if [[ -z "$ULTIMO_UID" || "$ULTIMO_UID" -lt "$UID_INICIAL" ]]; then
  NUEVO_UID=$UID_INICIAL
else
  NUEVO_UID=$((ULTIMO_UID + 1))
fi

PASSWORD=$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-12)
HASH=$(slappasswd -s "$PASSWORD")

PASSFILE=$(mktemp)
chmod 600 "$PASSFILE"
trap 'rm -f "$PASSFILE"' EXIT
read -rsp "Contraseña del administrador LDAP: " ADMINPW; echo
printf '%s' "$ADMINPW" > "$PASSFILE"
unset ADMINPW
ldapwhoami -x -D "$ADMIN_DN" -y "$PASSFILE" >/dev/null 2>&1 \
  || error "Contraseña del administrador incorrecta. No se ha cambiado nada."

# ---------- Mecanismo para deshacer ----------
HECHO_DNS=0; HECHO_LDAP=0; HECHO_CARPETA=0; HECHO_APACHE=0

deshacer() {
  set +e
  echo "Algo ha fallado. Deshaciendo los cambios..." >&2
  if [[ $HECHO_APACHE -eq 1 ]]; then
    a2dissite -q "$CLIENTE" >/dev/null 2>&1
    rm -f "$SITES/$CLIENTE.conf"
    systemctl reload apache2
    echo "  - Sitio de Apache retirado" >&2
  fi
  if [[ $HECHO_CARPETA -eq 1 ]]; then
    rm -rf "${HOSTING:?}/${CLIENTE:?}"
    echo "  - Carpeta borrada" >&2
  fi
  if [[ $HECHO_LDAP -eq 1 ]]; then
    ldapdelete -x -D "$ADMIN_DN" -y "$PASSFILE" "uid=$CLIENTE,$OU_CLIENTES" >/dev/null 2>&1
    echo "  - Entrada LDAP borrada" >&2
  fi
  if [[ $HECHO_DNS -eq 1 ]]; then
    cp "$ZONA.bak-alta" "$ZONA"
    rm -f "$ZONA.bak-alta"
    rndc reload "$DOMINIO" >/dev/null 2>&1
    echo "  - Zona DNS restaurada" >&2
  fi
  echo "No queda ningún resto de '$CLIENTE'." >&2
}
trap 'deshacer; exit 1' ERR

# ---------- 3. DNS ----------
cp "$ZONA" "$ZONA.bak-alta"
HECHO_DNS=1
HOY=$(date +%Y%m%d)
if [[ "${SERIAL_ACTUAL:0:8}" == "$HOY" ]]; then
  NUEVO_SERIAL=$((SERIAL_ACTUAL + 1))
else
  NUEVO_SERIAL="${HOY}01"
fi
sed -i "s/${SERIAL_ACTUAL}\([[:space:]]*;[[:space:]]*serial\)/${NUEVO_SERIAL}\1/" "$ZONA"
printf '%-8s IN  CNAME   srv\n' "$CLIENTE" >> "$ZONA"
if [[ "$FALLO_SIMULADO" == "dns" ]]; then echo "basura inválida" >> "$ZONA"; fi
if ! named-checkzone "$DOMINIO" "$ZONA" >/dev/null 2>&1; then
  echo "La zona no es válida." >&2
  deshacer; exit 1
fi
rndc reload "$DOMINIO" >/dev/null
echo "[3/6] DNS: $CLIENTE.$DOMINIO -> srv (serial $NUEVO_SERIAL)"

# ---------- 4. LDAP ----------
if [[ "$FALLO_SIMULADO" == "ldap" ]]; then false; fi
ldapadd -x -D "$ADMIN_DN" -y "$PASSFILE" >/dev/null <<LDIF
dn: uid=$CLIENTE,$OU_CLIENTES
objectClass: inetOrgPerson
objectClass: posixAccount
uid: $CLIENTE
cn: $CLIENTE
sn: $CLIENTE
uidNumber: $NUEVO_UID
gidNumber: $GID_CLIENTES
homeDirectory: $HOSTING/$CLIENTE
loginShell: /usr/sbin/nologin
userPassword: $HASH
LDIF
HECHO_LDAP=1
echo "[4/6] LDAP: uid=$CLIENTE (UID $NUEVO_UID, GID $GID_CLIENTES)"

# ---------- 5. Carpeta ----------
HECHO_CARPETA=1
mkdir -p "$HOSTING/$CLIENTE/public_html"
cat > "$HOSTING/$CLIENTE/public_html/index.html" <<HTML
<!DOCTYPE html>
<html lang="es">
<head><meta charset="utf-8"><title>$CLIENTE</title></head>
<body>
  <h1>Bienvenido, $CLIENTE</h1>
  <p>Esta es tu web en la Agencia Villar. Sustituye este fichero subiendo tu index.html por FTPS.</p>
</body>
</html>
HTML
chown -R "$NUEVO_UID:$GID_CLIENTES" "$HOSTING/$CLIENTE"
chmod -R u=rwX,go=rX "$HOSTING/$CLIENTE"
if [[ "$FALLO_SIMULADO" == "carpeta" ]]; then false; fi
echo "[5/6] Carpeta: $HOSTING/$CLIENTE/public_html"

# ---------- 6. Apache ----------
HECHO_APACHE=1
sed "s/CLIENTE/$CLIENTE/g" "$PLANTILLA_VHOST" > "$SITES/$CLIENTE.conf"
a2ensite -q "$CLIENTE"
if [[ "$FALLO_SIMULADO" == "apache" ]]; then false; fi
apache2ctl configtest >/dev/null 2>&1
systemctl reload apache2
echo "[6/6] Apache: sitio $CLIENTE.$DOMINIO activado"

# ---------- 7. Fin: datos de acceso ----------
trap - ERR
rm -f "$ZONA.bak-alta"
cat <<FIN

==================================================
 Cliente '$CLIENTE' dado de alta correctamente
==================================================
 Web:         http://$CLIENTE.$DOMINIO
 Servidor:    ftp.$DOMINIO (puerto 21)
 Cifrado:     FTP explícito sobre TLS (obligatorio)
 Usuario:     $CLIENTE
 Contraseña:  $PASSWORD
==================================================
 Guarde la contraseña: no se vuelve a mostrar.
FIN
