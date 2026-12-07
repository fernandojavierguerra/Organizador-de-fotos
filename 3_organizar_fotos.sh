#!/usr/bin/env bash
set -o nounset
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/comun.sh"
requisitos sha256sum base64 flock exiftool date mv mkdir dirname basename
preparar_rutas
tomar_bloqueo
[[ -s "$MANIFIESTO" ]] || error "No existe el manifiesto. Ejecuta primero 1_detectar_duplicados.sh"
[[ -e "$LOG_ORDEN" ]] || : > "$LOG_ORDEN"
declare -A ya_organizados=()
while IFS=$'\t' read -r tipo _ p64_log _; do
    [[ "$tipo" == "ORG" && -n "$p64_log" ]] && ya_organizados["$p64_log"]=1
done < "$LOG_ORDEN"
ordenados=0 errores=0
declare -A destinos_planificados=()
while IFS=$'\t' read -r h p64 k64 estado fecha_info; do
    actual=$(hash_archivo "$src") || actual=""
    [[ "$h" == "0000000000000000000000000000000000000000000000000000000000000000" || "$actual" == "$h" ]] || { aviso "El archivo cambió: $src"; ((errores+=1)); continue; }
    [[ "$h" == "0000000000000000000000000000000000000000000000000000000000000000" ]] && h="$actual"
    src=$(decodificar "$p64") || { ((errores+=1)); continue; }
    [[ -f "$src" ]] || { aviso "No se encuentra: $src"; ((errores+=1)); continue; }
    actual=$(hash_archivo "$src") || actual=""
    [[ "$actual" == "$h" ]] || { aviso "El archivo cambió: $src"; ((errores+=1)); continue; }
    # Fecha EXIF se obtiene aquí, una sola vez y solo para archivos únicos.
    fecha_info=$(obtener_fecha_archivo "$src") || { aviso "Sin fecha utilizable: $src"; ((errores+=1)); continue; }
    fecha="${fecha_info%%|*}"; origen_fecha="${fecha_info#*|}"
    anio="${fecha:0:4}"; mes="${fecha:5:2}"
    [[ -z "$ANIO_FILTRO" || "$anio" == "$ANIO_FILTRO" ]] || continue
    if [[ "$origen_fecha" == "carpeta" ]]; then fecha="${anio}-${mes}-00_carpeta"; fi
    filename=$(basename -- "$src"); ext="${filename##*.}"; ext="${ext,,}"
    dest="$DESTINO/$anio/$mes/${fecha}.${ext}"; n=1
    while [[ -e "$dest" || -n "${destinos_planificados[$dest]:-}" ]]; do dest="$DESTINO/$anio/$mes/${fecha}_${n}.${ext}"; ((n+=1)); done
    destinos_planificados["$dest"]=1
    if [[ "${DRY_RUN:-0}" == 1 ]]; then printf 'SIMULACION: %q -> %q\n' "$src" "$dest"; ((ordenados+=1)); continue; fi
    mkdir -p -- "$(dirname -- "$dest")" || { ((errores+=1)); continue; }
    printf 'PEND\t%s\t%s\t%s\n' "$h" "$p64" "$(codificar "$dest")" >> "$LOG_ORDEN"
    mv -n -- "$src" "$dest" || { aviso "Falló el movimiento: $src"; ((errores+=1)); continue; }
    [[ ! -e "$src" && -f "$dest" ]] || { aviso "Movimiento ambiguo: $src"; ((errores+=1)); continue; }
    despues=$(hash_archivo "$dest") || despues=""
    [[ "$despues" == "$h" ]] || { aviso "Hash destino incorrecto: $dest"; ((errores+=1)); continue; }
    printf 'ORG\t%s\t%s\t%s\n' "$h" "$p64" "$(codificar "$dest")" >> "$LOG_ORDEN"
    ya_organizados["$p64"]=1; ((ordenados+=1))
done < "$MANIFIESTO"
info "Archivos organizados: $ordenados | incidencias: $errores"
[[ "${DRY_RUN:-0}" != 1 ]] || info "Simulacion: no se movio ningun archivo."
