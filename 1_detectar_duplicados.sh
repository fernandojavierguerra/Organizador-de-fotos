#!/usr/bin/env bash
set -o nounset
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/comun.sh"
requisitos find sha256sum base64 awk realpath flock stat date wc mktemp mv
preparar_rutas
tomar_bloqueo

uso() {
    cat <<'EOF'
Uso:
  ./1_detectar_duplicados.sh              Inicia o continúa la detección
  ./1_detectar_duplicados.sh --estado     Muestra el progreso
  ./1_detectar_duplicados.sh --reiniciar  Reinicia inventario, progreso y manifiesto
EOF
}
case "${1:-}" in
  --reiniciar)
    rm -f -- "$INVENTARIO" "$PROGRESO" "$COMPLETADO" "$MANIFIESTO"
    info "Estado de detección reiniciado. La caché de hashes se conserva y se valida por firma."
    exit 0 ;;
  --estado)
    if [[ -s "$COMPLETADO" ]]; then
        info "Detección finalizada: $(cat "$COMPLETADO")"
    elif [[ -s "$PROGRESO" ]]; then
        read -r procesados total < "$PROGRESO"
        info "Progreso: $procesados de $total archivos."
    else
        info "No hay una detección iniciada."
    fi
    exit 0 ;;
  "" ) ;;
  * ) uso; exit 2 ;;
esac

[[ ! -s "$COMPLETADO" ]] || error "La detección ya está finalizada. Para repetirla usa --reiniciar."

if [[ ! -s "$INVENTARIO" ]]; then
    [[ ! -e "$MANIFIESTO" ]] || error "Hay un manifiesto previo sin inventario. Usa --reiniciar para comenzar de cero."
    info "Construyendo inventario..."
    tmp_inv=$(mktemp "$DIR_ESTADO/inventario.XXXXXX") || error "No se pudo crear inventario temporal"
    trap 'rm -f -- "${tmp_inv:-}"' EXIT INT TERM
    find "$ORIGEN" -type f -print0 > "$DIR_ESTADO/find.tmp" || error "Falló el recorrido del origen"
    while IFS= read -r -d '' f; do
        es_archivo_admitido "$f" || continue
        printf '%s\n' "$(codificar "$f")" >> "$tmp_inv"
    done < "$DIR_ESTADO/find.tmp"
    rm -f -- "$DIR_ESTADO/find.tmp"
    mv -- "$tmp_inv" "$INVENTARIO" || error "No se pudo guardar inventario"
    trap - EXIT INT TERM
    total=$(wc -l < "$INVENTARIO")
    printf '0 %s\n' "$total" > "$PROGRESO"
    printf '# Organizador Fotos 3.4 | SHA256<TAB>RUTA_B64<TAB>KEEPER_B64<TAB>ESTADO<TAB>FECHA_INFO\n' > "$MANIFIESTO"
fi
[[ -s "$PROGRESO" ]] || error "Falta el archivo de progreso. Usa --reiniciar."
read -r offset total_inv < "$PROGRESO"
[[ "$offset" =~ ^[0-9]+$ && "$total_inv" =~ ^[0-9]+$ ]] || error "Progreso inválido"

declare -A keeper_por_hash=() cache_sig=() cache_hash=()
if [[ -s "$MANIFIESTO" ]]; then
    while IFS=$'\t' read -r h p64 k64 estado fecha; do
        [[ "$h" =~ ^[a-fA-F0-9]{64}$ && "$estado" == "UNICO" ]] || continue
        p=$(decodificar "$p64") || continue
        [[ -f "$p" ]] && keeper_por_hash["$h"]="$p"
    done < "$MANIFIESTO"
fi
if [[ "$USAR_CACHE_HASH" == 1 && -s "$CACHE_HASH" ]]; then
    while IFS=$'\t' read -r cp64 csig chash; do
        [[ -n "$cp64" && "$chash" =~ ^[a-fA-F0-9]{64}$ ]] || continue
        cache_sig["$cp64"]="$csig"
        cache_hash["$cp64"]="$chash"
    done < "$CACHE_HASH"
fi

tmp_lote=$(mktemp "$DIR_ESTADO/lote.XXXXXX") || error "No se pudo crear lote temporal"
trap 'rm -f -- "${tmp_lote:-}"' EXIT INT TERM
procesados_lote=0 duplicados=0 errores=0 linea=0

while IFS= read -r p64; do
    ((linea+=1))
    (( linea <= offset )) && continue
    [[ -n "$p64" ]] || { ((errores+=1)); ((procesados_lote+=1)); continue; }
    f=$(decodificar "$p64") || { ((errores+=1)); ((procesados_lote+=1)); continue; }
    [[ -f "$f" ]] || { aviso "Desaparecido: $f"; ((errores+=1)); ((procesados_lote+=1)); continue; }

    h=""
    sig=$(firma_archivo "$f") || sig=""
    if [[ "$USAR_CACHE_HASH" == 1 && -n "$sig" && "${cache_sig[$p64]:-}" == "$sig" ]]; then
        h="${cache_hash[$p64]:-}"
    fi
    if [[ ! "$h" =~ ^[a-fA-F0-9]{64}$ ]]; then
        h=$(hash_archivo "$f") || h=""
        [[ "$h" =~ ^[a-fA-F0-9]{64}$ ]] || { aviso "No se pudo calcular SHA-256: $f"; ((errores+=1)); ((procesados_lote+=1)); continue; }
        if [[ "$USAR_CACHE_HASH" == 1 && -n "$sig" ]]; then
            printf '%s\t%s\t%s\n' "$p64" "$sig" "$h" >> "$CACHE_HASH"
            cache_sig["$p64"]="$sig"; cache_hash["$p64"]="$h"
        fi
    fi

    keeper="${keeper_por_hash[$h]:-}"
    if [[ -n "$keeper" && -f "$keeper" ]]; then
        printf '%s\t%s\t%s\tDUPLICADO\tSIN_FECHA\n' "$h" "$p64" "$(codificar "$keeper")" >> "$tmp_lote"
        ((duplicados+=1))
    else
        printf '%s\t%s\t-\tUNICO\tSIN_FECHA\n' "$h" "$p64" >> "$tmp_lote"
        keeper_por_hash["$h"]="$f"
    fi
    ((procesados_lote+=1))
    (( offset + procesados_lote >= total_inv )) && break
    [[ "$LIMITE_LOTE" -gt 0 && "$procesados_lote" -ge "$LIMITE_LOTE" ]] && break
done < "$INVENTARIO"

cat "$tmp_lote" >> "$MANIFIESTO" || error "No se pudo actualizar manifiesto"
rm -f -- "$tmp_lote"
trap - EXIT INT TERM
nuevo_offset=$((offset + procesados_lote))
printf '%s %s\n' "$nuevo_offset" "$total_inv" > "$PROGRESO.tmp"
mv -- "$PROGRESO.tmp" "$PROGRESO"

if (( nuevo_offset >= total_inv )); then
    printf 'fecha=%s archivos=%s\n' "$(date '+%F %T')" "$total_inv" > "$COMPLETADO"
    rm -f -- "$PROGRESO"
    info "Detección finalizada. Archivos inventariados: $total_inv."
else
    info "Lote terminado: $procesados_lote. Progreso: $nuevo_offset/$total_inv. Ejecuta nuevamente para continuar."
fi
info "Duplicados de este lote: $duplicados | Incidencias: $errores"
