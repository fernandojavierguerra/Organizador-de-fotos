#!/usr/bin/env bash
set -o nounset
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/comun.sh"
requisitos sha256sum base64 flock exiftool date mv mkdir dirname basename
preparar_rutas
tomar_bloqueo
[[ -s "$MANIFIESTO" ]] || error "No existe el manifiesto. Ejecuta primero 1_detectar_duplicados.sh"
[[ -e "$LOG_ORDEN" ]] || : > "$LOG_ORDEN"

HASH_OMITIDO="0000000000000000000000000000000000000000000000000000000000000000"

declare -A ya_organizados=()
while IFS=$'\t' read -r tipo _ p64_log _; do
    [[ "$tipo" == "ORG" && -n "$p64_log" ]] && ya_organizados["$p64_log"]=1
done < "$LOG_ORDEN"

ordenados=0 errores=0 pendientes_restantes=0
declare -A destinos_planificados=()
while IFS=$'\t' read -r h p64 k64 estado fecha_info; do
    [[ "$h" =~ ^[a-fA-F0-9]{64}$ && "$estado" == "UNICO" ]] || continue
    [[ -n "${ya_organizados[$p64]:-}" ]] && continue

    if [[ "$LIMITE_LOTE" -gt 0 && "$ordenados" -ge "$LIMITE_LOTE" ]]; then
        ((pendientes_restantes+=1))
        continue
    fi

    src=$(decodificar "$p64") || { ((errores+=1)); continue; }
    [[ -f "$src" ]] || { aviso "No se encuentra: $src"; ((errores+=1)); continue; }

    actual=$(hash_archivo "$src") || actual=""
    [[ -n "$actual" ]] || { aviso "No se pudo leer hash: $src"; ((errores+=1)); continue; }
    [[ "$h" == "$HASH_OMITIDO" || "$actual" == "$h" ]] || { aviso "El archivo cambió: $src"; ((errores+=1)); continue; }
    [[ "$h" == "$HASH_OMITIDO" ]] && h="$actual"

    # Fecha EXIF se obtiene aquí, una sola vez y solo para archivos únicos.
    fecha_info=$(obtener_fecha_archivo "$src") || { aviso "Sin fecha utilizable: $src"; ((errores+=1)); continue; }
    fecha="${fecha_info%%|*}"; origen_fecha="${fecha_info#*|}"
    anio="${fecha:0:4}"; mes="${fecha:5:2}"
    [[ -z "$ANIO_FILTRO" || "$anio" == "$ANIO_FILTRO" ]] || continue
    if [[ "$origen_fecha" == "carpeta" ]]; then fecha="${anio}-${mes}-00_carpeta"; fi

    filename=$(basename -- "$src"); ext="${filename##*.}"; ext="${ext,,}"
    dest="$DESTINO/$anio/$mes/${fecha}.${ext}"; n=1
    while [[ -e "$dest" || -n "${destinos_planificados[$dest]:-}" ]]; do
        dest="$DESTINO/$anio/$mes/${fecha}_${n}.${ext}"
        ((n+=1))
    done
    destinos_planificados["$dest"]=1

    if [[ "${DRY_RUN:-0}" == 1 ]]; then
        printf 'SIMULACION: %q -> %q\n' "$src" "$dest"
        ((ordenados+=1))
        continue
    fi

    mkdir -p -- "$(dirname -- "$dest")" || { ((errores+=1)); continue; }
    printf 'PEND\t%s\t%s\t%s\n' "$h" "$p64" "$(codificar "$dest")" >> "$LOG_ORDEN"
    mv -n -- "$src" "$dest" || { aviso "Falló el movimiento: $src"; ((errores+=1)); continue; }
    [[ ! -e "$src" && -f "$dest" ]] || { aviso "Movimiento ambiguo: $src"; ((errores+=1)); continue; }

    despues=$(hash_archivo "$dest") || despues=""
    [[ "$despues" == "$h" ]] || { aviso "Hash destino incorrecto: $dest"; ((errores+=1)); continue; }

    printf 'ORG\t%s\t%s\t%s\n' "$h" "$p64" "$(codificar "$dest")" >> "$LOG_ORDEN"
    ya_organizados["$p64"]=1
    ((ordenados+=1))
done < "$MANIFIESTO"

info "Lote archivos organizados: $ordenados | incidencias: $errores"
if (( pendientes_restantes > 0 )); then
    info "Quedan al menos $pendientes_restantes archivos unicos pendientes. Volvé a ejecutar para continuar."
else
    info "No quedan archivos unicos pendientes por organizar."
fi
[[ "${DRY_RUN:-0}" != 1 ]] || info "Simulacion: no se movio ningun archivo."
