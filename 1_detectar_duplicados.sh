#!/usr/bin/env bash
set -o nounset
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/comun.sh"
requisitos find sha256sum base64 awk realpath flock stat date
preparar_rutas
tomar_bloqueo

uso() {
    cat <<'EOF'
Uso:
  ./1_detectar_duplicados.sh              Continua o inicia la deteccion
  ./1_detectar_duplicados.sh --reiniciar  Descarta inventario/progreso y empieza de cero
  ./1_detectar_duplicados.sh --estado     Muestra el progreso
EOF
}
case "${1:-}" in
  --reiniciar)
    rm -f -- "$INVENTARIO" "$PROGRESO" "$MANIFIESTO"
    info "Estado de deteccion reiniciado."
    ;;
  --estado)
    if [[ -s "$PROGRESO" ]]; then
      read -r procesados total < "$PROGRESO"
      info "Progreso: $procesados de $total archivos del inventario."
    else
      info "No hay una deteccion en curso."
    fi
    exit 0
    ;;
  "" ) ;;
  * ) uso; exit 2 ;;
esac

# El inventario se crea una sola vez: TAMANO<TAB>RUTA_B64
if [[ ! -s "$INVENTARIO" ]]; then
    info "Construyendo inventario de archivos y tamaños..."
    tmp_inv=$(mktemp "$DIR_ESTADO/inventario.XXXXXX") || error "No se pudo crear inventario temporal"
    trap 'rm -f -- "${tmp_inv:-}"' EXIT INT TERM
    while IFS= read -r -d '' f; do
        es_archivo_admitido "$f" || continue
        sz=$(stat -c '%s' -- "$f" 2>/dev/null) || continue
        printf '%s\t%s\n' "$sz" "$(codificar "$f")" >> "$tmp_inv"
    done < <(find "$ORIGEN" -type f -print0)
    mv -- "$tmp_inv" "$INVENTARIO" || error "No se pudo guardar el inventario"
    trap - EXIT INT TERM
    printf '0 %s\n' "$(wc -l < "$INVENTARIO")" > "$PROGRESO"
    printf '# Organizador Fotos 3.3 | SHA256<TAB>RUTA_B64<TAB>KEEPER_B64<TAB>ESTADO<TAB>FECHA_INFO\n' > "$MANIFIESTO"
fi

[[ -s "$PROGRESO" ]] || printf '0 %s\n' "$(wc -l < "$INVENTARIO")" > "$PROGRESO"
read -r offset total_inv < "$PROGRESO"
[[ "$offset" =~ ^[0-9]+$ && "$total_inv" =~ ^[0-9]+$ ]] || error "Archivo de progreso invalido"

# Mapa global de frecuencia de tamaños (instantaneo en memoria)
declare -A conteo_tamano=()
while IFS=$'\t' read -r sz _; do
    [[ "$sz" =~ ^[0-9]+$ ]] && ((conteo_tamano["$sz"]+=1))
done < "$INVENTARIO"

# Índice global en memoria: incluye todos los lotes ya procesados.
declare -A keeper_por_hash=()
declare -A cache_sig=()
declare -A cache_hash=()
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
procesados_lote=0 duplicados=0 errores=0 omitidos_tamano=0
linea=0

while IFS=$'\t' read -r sz_inv p64; do
    ((linea+=1))
    (( linea <= offset )) && continue
    [[ -n "$p64" ]] || continue
    f=$(decodificar "$p64") || { ((errores+=1)); continue; }
    [[ -f "$f" ]] || { aviso "Archivo desaparecido, se omite: $f"; ((errores+=1)); ((procesados_lote+=1)); continue; }

    # Optimización: si ningún otro archivo pesa lo mismo, no hace falta leer el archivo
    if [[ "${conteo_tamano[$sz_inv]:-0}" -le 1 ]]; then
        printf '0000000000000000000000000000000000000000000000000000000000000000\t%s\t-\tUNICO\tSIN_FECHA\n' "$p64" >> "$tmp_lote"
        ((omitidos_tamano+=1))
        ((procesados_lote+=1))
        (( offset + procesados_lote >= total_inv )) && break
        [[ "$LIMITE_LOTE" -gt 0 && "$procesados_lote" -ge "$LIMITE_LOTE" ]] && break
        continue
    fi

    h=""
    if [[ "$USAR_CACHE_HASH" == 1 ]]; then
        sig=$(stat -c '%s:%Y' -- "$f" 2>/dev/null) || sig=""
        if [[ -n "$sig" && -n "${cache_sig[$p64]:-}" && "${cache_sig[$p64]}" == "$sig" ]]; then
            h="${cache_hash[$p64]}"
        fi
    fi
    if [[ -z "$h" ]]; then
        h=$(hash_archivo "$f") || { aviso "No se pudo calcular SHA-256: $f"; ((errores+=1)); ((procesados_lote+=1)); continue; }
        if [[ "$USAR_CACHE_HASH" == 1 ]]; then
            sig=$(stat -c '%s:%Y' -- "$f" 2>/dev/null) || sig=""
            if [[ -n "$sig" ]]; then
                printf '%s\t%s\t%s\n' "$p64" "$sig" "$h" >> "$CACHE_HASH"
            fi
        fi
    fi

    keeper="${keeper_por_hash[$h]:-}"
    if [[ -n "$keeper" && -f "$keeper" ]]; then
        k64=$(codificar "$keeper")
        printf '%s\t%s\t%s\tDUPLICADO\tSIN_FECHA\n' "$h" "$p64" "$k64" >> "$tmp_lote"
        ((duplicados+=1))
    else
        printf '%s\t%s\t-\tUNICO\tSIN_FECHA\n' "$h" "$p64" >> "$tmp_lote"
        keeper_por_hash["$h"]="$f"
    fi
    ((procesados_lote+=1))
    (( offset + procesados_lote >= total_inv )) && break
    [[ "$LIMITE_LOTE" -gt 0 && "$procesados_lote" -ge "$LIMITE_LOTE" ]] && break
done < "$INVENTARIO"

cat "$tmp_lote" >> "$MANIFIESTO" || error "No se pudo actualizar el manifiesto"
rm -f -- "$tmp_lote"
trap - EXIT INT TERM

nuevo_offset=$((offset + procesados_lote))
printf '%s %s\n' "$nuevo_offset" "$total_inv" > "$PROGRESO.tmp"
mv -- "$PROGRESO.tmp" "$PROGRESO"

if (( nuevo_offset >= total_inv )); then
    rm -f -- "$PROGRESO"
    info "Deteccion finalizada. Archivos del inventario: $total_inv."
    info "Manifiesto: $MANIFIESTO"
else
    info "Lote terminado: $procesados_lote archivos. Progreso: $nuevo_offset/$total_inv."
    info "Volvé a ejecutar el mismo comando para continuar."
fi
info "Duplicados: $duplicados | Sin hash (tamaño unico): $omitidos_tamano | Incidencias: $errores"
