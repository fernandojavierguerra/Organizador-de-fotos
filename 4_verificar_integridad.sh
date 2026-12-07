#!/usr/bin/env bash
set -o nounset
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/comun.sh"
requisitos sha256sum base64 flock
preparar_rutas
tomar_bloqueo
[[ -s "$MANIFIESTO" ]] || error "No existe el manifiesto"
declare -A log_dup_dest=() log_org_dest=()
if [[ -f "$LOG_DUP" ]]; then
 while IFS=$'\t' read -r tipo _ p64_log dest_b64; do
  [[ "$tipo" == "DUP" && -n "$p64_log" ]] && log_dup_dest["$p64_log"]="$dest_b64"
 done < "$LOG_DUP"
fi
if [[ -f "$LOG_ORDEN" ]]; then
 while IFS=$'\t' read -r tipo _ p64_log dest_b64; do
  [[ "$tipo" == "ORG" && -n "$p64_log" ]] && log_org_dest["$p64_log"]="$dest_b64"
 done < "$LOG_ORDEN"
fi
ok=0 faltantes=0 alterados=0 pendientes=0 keeper_faltante=0
while IFS=$'\t' read -r h p64 k64 estado _; do
 [[ "$h" =~ ^[a-fA-F0-9]{64}$ ]] || continue
 original=$(decodificar "$p64") || { ((faltantes+=1)); continue; }
 actual_path="$original"
 if [[ "$estado" == "DUPLICADO" ]]; then
  keeper=$(decodificar "$k64") || keeper=""
  if [[ -n "$keeper" ]]; then
   if [[ ! -f "$keeper" ]]; then printf 'KEEPER_FALTANTE\t%s\n' "$keeper"; ((keeper_faltante+=1))
   else kh=$(hash_archivo "$keeper") || kh=""; [[ "$kh" == "$h" ]] || { printf 'KEEPER_ALTERADO\t%s\n' "$keeper"; ((alterados+=1)); }
   fi
  fi
  row="${log_dup_dest[$p64]:-}"
  [[ -n "$row" ]] && actual_path=$(decodificar "$row") || ((pendientes+=1))
 else
  row="${log_org_dest[$p64]:-}"
  [[ -n "$row" ]] && actual_path=$(decodificar "$row") || ((pendientes+=1))
 fi
 if [[ ! -f "$actual_path" ]]; then printf 'FALTANTE\t%s\n' "$actual_path"; ((faltantes+=1)); continue; fi
 got=$(hash_archivo "$actual_path") || got=""
 if [[ "$got" != "$h" ]]; then printf 'HASH_DISTINTO\t%s\n' "$actual_path"; ((alterados+=1)); else ((ok+=1)); fi
done < "$MANIFIESTO"
{
 printf 'VERIFICACION DE INTEGRIDAD - %s\n' "$(date)"
 printf 'Correctos: %s\nFaltantes: %s\nHashes distintos: %s\nPendientes: %s\nKeepers faltantes: %s\n' "$ok" "$faltantes" "$alterados" "$pendientes" "$keeper_faltante"
} > "$DIR_REPORTES/integridad.txt"
info "Correctos=$ok faltantes=$faltantes hashes_distintos=$alterados pendientes=$pendientes keepers_faltantes=$keeper_faltante"
[[ "$faltantes" -eq 0 && "$alterados" -eq 0 && "$keeper_faltante" -eq 0 ]]
