# Alojamiento web para una agencia · agenciaVillar.lan

Proyecto de Despliegue de Aplicaciones Web (2.º DAW): BIND, OpenLDAP, ProFTPD (FTPS + LDAP) y Apache
trabajando juntos, con alta de clientes automatizada.

## Entorno
- Servidor `srv` / `ns1`: Ubuntu Server 24.04 en Hyper-V, `192.168.30.10`
- Cliente: Windows, `192.168.30.20` (red interna `192.168.30.0/24`)
- Dominio `agenciaVillar.lan` · Base LDAP `dc=agenciaVillar,dc=lan`

## Estructura
| Carpeta | Contenido |
|---|---|
| `red/` | Netplan: IP fija en la red de la agencia y DNS propio |
| `dns/` | BIND: opciones (ACL, recursión interna, sin transferencias) y zonas directa e inversa |
| `ldap/` | Estructura del directorio, reglas de acceso (ACL) y cliente de prueba |
| `ftp/` | ProFTPD: configuración general, módulos, FTPS (`tls.conf`) y autenticación LDAP (`ldap.conf`) |
| `apache/` | Plantilla de sitio virtual por cliente y `ServerName` global |
| `scripts/` | `alta-cliente.sh` |

## Uso del script
sudo ./scripts/alta-cliente.sh <jenna>
Valida el nombre, comprueba que el cliente no existe, calcula el siguiente UID, genera una contraseña,
y da de alta el registro DNS, la cuenta LDAP, la carpeta y el sitio de Apache. Si algo falla, deshace
los cambios en orden inverso. La contraseña del administrador LDAP se pide al ejecutarlo.

## Seguridad del repositorio
Las contraseñas aparecen como `CAMBIAR`. Las claves privadas, copias de seguridad y capturas de tráfico
están excluidas en `.gitignore`.
