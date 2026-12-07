#!/usr/bin/env bash
set -o nounset
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/comun.sh"
requisitos sha256sum base64 flock exiftool date mv mkdir dirname basename
preparar_rutas
tomar_bloqueo
[[ -s "$MANIFIESTO" && -s "$COMPLETADO" ]] || error "La detección no está finalizada."
[[ -e "$LOG_ORDEN" ]] || : > "$LOG_ORDEN"
[[ "${DRY_RUN:-0}" == 1 ]] || recuperar_pendientes "$LOG_ORDEN" "ORG"

declare -A ya_organizados=() destinos_planificados=()
while IFS=$'\t' read -r tipo h p64 d64; do
    [[ "$tipo" == "ORG" && -n "$p64" ]] && ya_organizados["$p64"]=1
done < "$LOG_ORDEN"

ordenados=0 errores=0 pendientes=0
while IFS=$'\t' read -r h p64 k64 estado _; do
    [[ "$h" =~ ^[a-fA-F0-9]{64}$ && "$estado" == "UNICO" ]] || continue
    [[ -n "${ya_organizados[$p64]:-}" ]] && continue
    if [[ "$LIMITE_LOTE" -gt 0 && "$ordenados" -ge "$LIMITE_LOTE" ]]; then
        ((pendientes+=1)); continue
    fi
    src=$(decodificar "$p64") || { ((errores+=1)); continue; }
    [[ -f "$src" ]] || { aviso "No se encuentra: $src"; ((errores+=1)); continue; }
    actual=$(hash_archivo "$src") || actual=""
    [[ "$actual" == "$h" ]] || { aviso "Hash cambió o no se pudo leer: $src"; ((errores+=1)); continue; }

    fecha_info=$(obtener_fecha_archivo "$src") || { aviso "Sin fecha utilizable: $src"; ((errores+=1)); continue; }
    fecha="${fecha_info%%|*}"
    anio="${fecha:0:4}"; mes="${fecha:5:2}"
    [[ -z "$ANIO_FILTRO" || "$anio" == "$ANIO_FILTRO" ]] || continue
    filename=$(basename -- "$src"); ext="${filename##*.}"; ext="${ext,,}"
    dest="$DESTINO/$anio/$mes/${fecha}.${ext}"; n=1
    while [[ -e "$dest" || -n "${destinos_planificados[$dest]:-}" ]]; do
        dest="$DESTINO/$anio/$mes/${fecha}_${n}.${ext}"; ((n+=1))
    done
    destinos_planificados["$dest"]=1

    if [[ "${DRY_RUN:-0}" == 1 ]]; then
        printf 'SIMULACION: %q -> %q\n' "$src" "$dest"
        ((ordenados+=1)); continue
    fi
    mkdir -p -- "$(dirname -- "$dest")" || { ((errores+=1)); continue; }
    p64_dest=$(codificar "$dest")
    printf 'PEND\t%s\t%s\t%s\n' "$h" "$p64" "$p64_dest" >> "$LOG_ORDEN" || error "No se pudo registrar PEND"
    mv -n -- "$src" "$dest" || { aviso "Falló movimiento: $src"; ((errores+=1)); continue; }
    [[ ! -e "$src" && -f "$dest" ]] || { aviso "Movimiento ambiguo: $src"; ((errores+=1)); continue; }
    despues=$(hash_archivo "$dest") || despues=""
    [[ "$despues" == "$h" ]] || { aviso "Hash destino incorrecto: $dest"; ((errores+=1)); continue; }
    printf 'ORG\t%s\t%s\t%s\n' "$h" "$p64" "$p64_dest" >> "$LOG_ORDEN" || error "No se pudo confirmar movimiento"
    ya_organizados["$p64"]=1
    ((ordenados+=1))
done < "$MANIFIESTO"
info "Archivos organizados en este lote: $ordenados | incidencias: $errores"
(( pendientes == 0 )) || info "Quedan al menos $pendientes archivos para próximos lotes."
[[ "${DRY_RUN:-0}" != 1 ]] || info "Simulación: no se movió ningún archivo."
