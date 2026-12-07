#!/usr/bin/env bash
set -o nounset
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
COMPLETADO="$DIR_ESTADO/deteccion_completada"
CACHE_HASH="$DIR_ESTADO/cache_hash.tsv"
LOCK_FILE="$DESTINO/.organizador_v3.lock"
LOG_DUP="$DIR_LOG/movimientos_duplicados.tsv"
LOG_ORDEN="$DIR_LOG/movimientos_organizacion.tsv"
HASH_OMITIDO="0000000000000000000000000000000000000000000000000000000000000000"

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
    # realpath -m resuelve componentes existentes/enlaces sin crear directorios.
    DESTINO_REAL=$(realpath -m -- "$DESTINO") || error "No se pudo resolver DESTINO"
    [[ "$DESTINO_REAL" != "$ORIGEN_REAL" ]] || error "ORIGEN y DESTINO no pueden ser iguales"
    case "$DESTINO_REAL/" in "$ORIGEN_REAL/"*) error "DESTINO no puede estar dentro de ORIGEN";; esac
    case "$ORIGEN_REAL/" in "$DESTINO_REAL/"*) error "DESTINO no puede contener ORIGEN";; esac
    mkdir -p -- "$DESTINO" "$DIR_REPORTES" "$DIR_DUP" "$DIR_LOG" "$DIR_ESTADO" || error "No se pudieron crear las carpetas"
    DESTINO_REAL=$(realpath -e -- "$DESTINO") || error "No se pudo resolver DESTINO"
    case "$DESTINO_REAL/" in "$ORIGEN_REAL/"*) error "DESTINO resuelve dentro de ORIGEN";; esac
}

tomar_bloqueo() {
    exec 9>"$LOCK_FILE" || error "No se pudo abrir el archivo de bloqueo"
    flock -n 9 || error "Otro proceso del organizador esta en ejecucion"
}

codificar() { printf '%s' "$1" | base64 -w0; }
decodificar() { printf '%s' "$1" | base64 -d; }
hash_archivo() { sha256sum -- "$1" | awk '{print $1}'; }
firma_archivo() { stat -c '%s:%y:%z:%i' -- "$1" 2>/dev/null; }

es_archivo_admitido() {
    local f="$1" ext="${1##*.}" e
    ext="${ext,,}"
    for e in "${EXTENSIONES[@]}"; do [[ "$ext" == "$e" ]] && return 0; done
    return 1
}

obtener_fecha_archivo() {
    local f="$1" tag val d rel
    while IFS=$'\t' read -r tag val; do
        if [[ "$val" =~ ^[0-9]{4}:[0-9]{2}:[0-9]{2}_[0-9]{2}:[0-9]{2}:[0-9]{2}$ ]]; then
            d="${val:0:4}-${val:5:2}-${val:8:2}_${val:11:2}-${val:14:2}-${val:17:2}"
            if date -d "${val:0:4}-${val:5:2}-${val:8:2} ${val:11:2}:${val:14:2}:${val:17:2}" >/dev/null 2>&1; then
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

# Devuelve el destino registrado para una ruta original, si existe.
buscar_destino_log() {
    local log="$1" tipo_buscado="$2" ruta64="$3" tipo h p64 d64
    [[ -f "$log" ]] || return 1
    while IFS=$'\t' read -r tipo h p64 d64; do
        if [[ "$tipo" == "$tipo_buscado" && "$p64" == "$ruta64" && -n "$d64" ]]; then
            printf '%s' "$d64"
            return 0
        fi
    done < "$log"
    return 1
}

# Recupera un PEND si el destino existe, el origen ya no existe y el hash coincide.
recuperar_pendientes() {
    local log="$1" final_tipo="$2" tipo h p64 d64 src dst got
    [[ -f "$log" ]] || return 0
    local -A terminados=()
    while IFS=$'\t' read -r tipo h p64 d64; do
        [[ "$tipo" == "$final_tipo" ]] && terminados["$p64"]=1
    done < "$log"
    while IFS=$'\t' read -r tipo h p64 d64; do
        [[ "$tipo" == "PEND" && -n "$p64" && -n "$d64" ]] || continue
        [[ -n "${terminados[$p64]:-}" ]] && continue
        src=$(decodificar "$p64") || continue
        dst=$(decodificar "$d64") || continue
        if [[ ! -e "$src" && -f "$dst" ]]; then
            got=$(hash_archivo "$dst") || got=""
            if [[ "$got" == "$h" ]]; then
                printf '%s\t%s\t%s\t%s\n' "$final_tipo" "$h" "$p64" "$d64" >> "$log"
                terminados["$p64"]=1
                info "Recuperado movimiento pendiente: $dst"
            fi
        fi
    done < "$log"
}
