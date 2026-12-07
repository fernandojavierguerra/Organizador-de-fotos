#!/usr/bin/env bash
set -o pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
CONFIG_FILE="$SCRIPT_DIR/configuracion.conf"
[[ -r "$CONFIG_FILE" ]] || { echo "ERROR: No se encuentra $CONFIG_FILE" >&2; exit 1; }
# shellcheck source=/dev/null
source "$CONFIG_FILE"

MANIFIESTO="$DESTINO/indice_archivos.tsv"
DIR_REPORTES="$DESTINO/reportes"
DIR_DUP="$DESTINO/Duplicados"
DIR_LOG="$DESTINO/logs"
DIR_ESTADO="$DESTINO/estado_deteccion"
INVENTARIO="$DIR_ESTADO/inventario.b64"
PROGRESO="$DIR_ESTADO/progreso"
CACHE_HASH="$DIR_ESTADO/cache_hash.tsv"
LOCK_FILE="$DESTINO/.organizador_v3.lock"
LOG_DUP="$DIR_LOG/movimientos_duplicados.tsv"
LOG_ORDEN="$DIR_LOG/movimientos_organizacion.tsv"

error() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
aviso() { printf 'AVISO: %s\n' "$*" >&2; }
info() { printf '%s\n' "$*"; }

requisitos() {
    local c
    for c in "$@"; do command -v "$c" >/dev/null 2>&1 || error "Falta el comando requerido: $c"; done
}

preparar_rutas() {
    [[ -d "$ORIGEN" ]] || error "No existe ORIGEN: $ORIGEN"
    [[ "$LIMITE_LOTE" =~ ^[0-9]+$ ]] || error "LIMITE_LOTE debe ser entero >= 0"
    [[ -z "$ANIO_FILTRO" || "$ANIO_FILTRO" =~ ^[0-9]{4}$ ]] || error "ANIO_FILTRO debe tener cuatro digitos"
    [[ "$USAR_CACHE_HASH" == 0 || "$USAR_CACHE_HASH" == 1 ]] || error "USAR_CACHE_HASH debe ser 0 o 1"
    ORIGEN_REAL=$(realpath -e -- "$ORIGEN") || error "No se pudo resolver ORIGEN"
    # Resolver DESTINO sin crearlo dentro de ORIGEN.
    DESTINO_PADRE=$(dirname -- "$DESTINO")
    mkdir -p -- "$DESTINO_PADRE" || error "No se pudo crear el padre de DESTINO"
    PADRE_REAL=$(realpath -e -- "$DESTINO_PADRE") || error "No se pudo resolver el padre de DESTINO"
    DESTINO_REAL="$PADRE_REAL/$(basename -- "$DESTINO")"
    [[ "$DESTINO_REAL" != "$ORIGEN_REAL" ]] || error "ORIGEN y DESTINO no pueden ser iguales"
    case "$DESTINO_REAL/" in "$ORIGEN_REAL/"*) error "DESTINO no puede estar dentro de ORIGEN";; esac
    mkdir -p -- "$DESTINO" "$DIR_REPORTES" "$DIR_DUP" "$DIR_LOG" "$DIR_ESTADO" || error "No se pudieron crear las carpetas"
    DESTINO_REAL=$(realpath -e -- "$DESTINO") || error "No se pudo resolver DESTINO"
    case "$DESTINO_REAL/" in "$ORIGEN_REAL/"*) error "DESTINO no puede estar dentro de ORIGEN";; esac
}

tomar_bloqueo() {
    exec 9>"$LOCK_FILE" || error "No se pudo abrir el archivo de bloqueo"
    flock -n 9 || error "Otro proceso del organizador esta en ejecucion"
}

codificar() { printf '%s' "$1" | base64 -w0; }
decodificar() { printf '%s' "$1" | base64 -d; }
hash_archivo() { sha256sum -- "$1" | awk '{print $1}'; }

es_archivo_admitido() {
    local f="$1" ext="${1##*.}" e
    ext="${ext,,}"
    for e in "${EXTENSIONES[@]}"; do [[ "$ext" == "$e" ]] && return 0; done
    return 1
}

obtener_fecha_archivo() {
    local f="$1" tag val d y m rel
    while IFS=$'\t' read -r tag val; do
        if [[ "$val" =~ ^[0-9]{4}:[0-9]{2}:[0-9]{2} ]]; then
            d="${val//:/-}"
            d="${d:0:10}_${val:11:8}"
            d="${d//:/-}"
            if date -d "${d//_/ }" '+%Y-%m-%d_%H-%M-%S' >/dev/null 2>&1; then
                printf '%s|exif:%s\n' "$d" "$tag"; return 0
            fi
        fi
    done < <(exiftool -s -t -d '%Y:%m:%d_%H:%M:%S' -DateTimeOriginal -CreateDate -MediaCreateDate -- "$f" 2>/dev/null)
    rel="${f#"$ORIGEN"/}"
    if [[ "$rel" =~ (^|/)(19[0-9]{2}|20[0-9]{2})[-_/](0[1-9]|1[0-2])(/|$) ]]; then
        printf '%s-%s-01_00-00-00|carpeta\n' "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"; return 0
    fi
    d=$(date -r "$f" '+%Y-%m-%d_%H-%M-%S' 2>/dev/null) || return 1
    [[ "$d" =~ ^(19[0-9]{2}|20[0-9]{2})- ]] || return 1
    printf '%s|modificacion\n' "$d"
}
