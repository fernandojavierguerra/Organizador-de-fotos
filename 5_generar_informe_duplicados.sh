#!/usr/bin/env bash
#
# Genera DESTINO/informe_duplicados.csv usando DESTINO/indice_archivos.tsv
# definido en configuracion.conf.
# No modifica ni mueve fotos o videos.
#
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
CONFIG_FILE="$SCRIPT_DIR/configuracion.conf"

error() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

[[ -r "$CONFIG_FILE" ]] || error "No se encuentra configuracion.conf en: $SCRIPT_DIR"

# configuracion.conf es un archivo Bash del propio Organizador de Fotos.
# shellcheck source=/dev/null
source "$CONFIG_FILE"

[[ -n "${DESTINO:-}" ]] || error "DESTINO no está definido en configuracion.conf"

MANIFIESTO="$DESTINO/indice_archivos.tsv"
SALIDA="$DESTINO/informe_duplicados.csv"

[[ -d "$DESTINO" ]] || error "No existe la carpeta DESTINO: $DESTINO"
[[ -f "$MANIFIESTO" && -r "$MANIFIESTO" ]] || error "No se puede leer el manifiesto: $MANIFIESTO"
command -v python3 >/dev/null 2>&1 || error "Se necesita Python 3."

python3 - "$MANIFIESTO" "$SALIDA" <<'PY'
import base64
import binascii
import csv
import os
import sys
import tempfile

entrada, salida = sys.argv[1], sys.argv[2]
cabecera_csv = [
    "Hash SHA-256",
    "Original conservado",
    "Duplicado",
    "Estado",
    "Fecha info",
]

def decodificar(valor, numero_linea, campo):
    try:
        return base64.b64decode(valor, validate=True).decode("utf-8")
    except (binascii.Error, UnicodeDecodeError, ValueError) as exc:
        raise ValueError(
            f"Línea {numero_linea}: Base64 inválido en {campo}: {exc}"
        ) from exc

directorio = os.path.dirname(os.path.abspath(salida))
temporario = None
duplicados = unicos = otros = 0

try:
    # El temporal se crea dentro de DESTINO; el CSV final se reemplaza
    # únicamente cuando la generación termina correctamente.
    fd, temporario = tempfile.mkstemp(
        prefix=".informe_duplicados_", suffix=".tmp", dir=directorio
    )

    with os.fdopen(fd, "w", encoding="utf-8-sig", newline="") as csvfile:
        escritor = csv.writer(
            csvfile, delimiter=";", quotechar='"',
            quoting=csv.QUOTE_MINIMAL, lineterminator="\n"
        )
        escritor.writerow(cabecera_csv)

        with open(entrada, "r", encoding="utf-8", newline="") as manifiesto:
            for numero_linea, linea in enumerate(manifiesto, start=1):
                linea = linea.rstrip("\r\n")
                if not linea or linea.startswith("#"):
                    continue

                campos = linea.split("\t")
                if len(campos) != 5:
                    raise ValueError(
                        f"Línea {numero_linea}: se esperaban 5 columnas TSV; "
                        f"se encontraron {len(campos)}."
                    )

                hash_sha, ruta_b64, keeper_b64, estado, fecha_info = campos

                if estado == "DUPLICADO":
                    original = decodificar(keeper_b64, numero_linea, "KEEPER_B64")
                    duplicado = decodificar(ruta_b64, numero_linea, "RUTA_B64")
                    escritor.writerow([
                        hash_sha, original, duplicado, estado, fecha_info
                    ])
                    duplicados += 1
                elif estado == "UNICO":
                    unicos += 1
                else:
                    otros += 1

    os.replace(temporario, salida)
    temporario = None

except (OSError, UnicodeError, ValueError) as exc:
    print(f"ERROR: {exc}", file=sys.stderr)
    if temporario and os.path.exists(temporario):
        os.unlink(temporario)
    sys.exit(1)

print("Informe generado correctamente.")
print(f"Manifiesto: {entrada}")
print(f"Informe:    {salida}")
print(f"Duplicados incluidos: {duplicados}")
print(f"Archivos únicos ignorados: {unicos}")
if otros:
    print(f"Otros estados ignorados: {otros}")
print("Formato: CSV UTF-8 con BOM, separado por punto y coma (;).")
PY
