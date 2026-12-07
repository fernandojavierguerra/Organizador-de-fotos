#!/usr/bin/env bash
set -o nounset
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/comun.sh"
requisitos sha256sum base64 flock mv mkdir dirname basename
preparar_rutas
tomar_bloqueo
[[ -s "$MANIFIESTO" && -s "$COMPLETADO" ]] || error "La detección no está finalizada."
[[ -e "$LOG_DUP" ]] || : > "$LOG_DUP"
[[ "${DRY_RUN:-0}" == 1 ]] || recuperar_pendientes "$LOG_DUP" "DUP"

declare -A ya_movidos=()
while IFS=$'\t' read -r tipo h p64 d64; do
    [[ "$tipo" == "DUP" && -n "$p64" ]] && ya_movidos["$p64"]=1
done < "$LOG_DUP"

mover=0 errores=0 pendientes=0
while IFS=$'\t' read -r h p64 k64 estado _; do
    [[ "$h" =~ ^[a-fA-F0-9]{64}$ && "$estado" == "DUPLICADO" ]] || continue
    [[ -n "${ya_movidos[$p64]:-}" ]] && continue
    if [[ "$LIMITE_LOTE" -gt 0 && "$mover" -ge "$LIMITE_LOTE" ]]; then
        ((pendientes+=1)); continue
    fi
    src=$(decodificar "$p64") || { ((errores+=1)); continue; }
    keeper=$(decodificar "$k64") || { ((errores+=1)); continue; }
    [[ -f "$src" && -f "$keeper" ]] || { aviso "Falta origen o keeper: $src"; ((errores+=1)); continue; }
    sh=$(hash_archivo "$src") || sh=""
    kh=$(hash_archivo "$keeper") || kh=""
    [[ "$sh" == "$h" && "$kh" == "$h" ]] || { aviso "Hash cambió o keeper inválido: $src"; ((errores+=1)); continue; }

    name=$(basename -- "$src"); dest="$DIR_DUP/$name"; n=1
    while [[ -e "$dest" ]]; do dest="$DIR_DUP/${n}_$name"; ((n+=1)); done
    if [[ "${DRY_RUN:-0}" == 1 ]]; then
        printf 'SIMULACION: %q -> %q\n' "$src" "$dest"
        ((mover+=1)); continue
    fi
    p64_dest=$(codificar "$dest")
    printf 'PEND\t%s\t%s\t%s\n' "$h" "$p64" "$p64_dest" >> "$LOG_DUP" || error "No se pudo registrar PEND"
    mv -n -- "$src" "$dest" || { aviso "Falló el movimiento: $src"; ((errores+=1)); continue; }
    [[ ! -e "$src" && -f "$dest" ]] || { aviso "Movimiento ambiguo: $src"; ((errores+=1)); continue; }
    dh=$(hash_archivo "$dest") || dh=""
    [[ "$dh" == "$h" ]] || { aviso "Hash destino incorrecto: $dest"; ((errores+=1)); continue; }
    printf 'DUP\t%s\t%s\t%s\n' "$h" "$p64" "$p64_dest" >> "$LOG_DUP" || error "No se pudo confirmar movimiento"
    ya_movidos["$p64"]=1
    ((mover+=1))
done < "$MANIFIESTO"
info "Duplicados movidos en este lote: $mover | incidencias: $errores"
(( pendientes == 0 )) || info "Quedan al menos $pendientes duplicados para próximos lotes."
[[ "${DRY_RUN:-0}" != 1 ]] || info "Simulación: no se movió ningún archivo."
