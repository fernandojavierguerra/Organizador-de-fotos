#!/usr/bin/env bash
set -o nounset
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/comun.sh"
requisitos sha256sum base64 flock
preparar_rutas
tomar_bloqueo
[[ -s "$MANIFIESTO" ]] || error "No existe el manifiesto"

HASH_OMITIDO="0000000000000000000000000000000000000000000000000000000000000000"

declare -A log_dup_dest=() log_org_dest=() log_org_hash=()
if [[ -f "$LOG_DUP" ]]; then
 while IFS=$'\t' read -r tipo _ p64_log dest_b64; do
  [[ "$tipo" == "DUP" && -n "$p64_log" ]] && log_dup_dest["$p64_log"]="$dest_b64"
 done < "$LOG_DUP"
fi
if [[ -f "$LOG_ORDEN" ]]; then
 while IFS=$'\t' read -r tipo h_log p64_log dest_b64; do
  if [[ "$tipo" == "ORG" && -n "$p64_log" ]]; then
   log_org_dest["$p64_log"]="$dest_b64"
   [[ "$h_log" =~ ^[a-fA-F0-9]{64}$ ]] && log_org_hash["$p64_log"]="$h_log"
  fi
 done < "$LOG_ORDEN"
fi

ok=0 faltantes=0 alterados=0 pendientes=0 keeper_faltante=0
while IFS=$'\t' read -r h p64 k64 estado _; do
 [[ "$h" =~ ^[a-fA-F0-9]{64}$ ]] || continue
 original=$(decodificar "$p64") || { ((faltantes+=1)); continue; }
 actual_path="$original"
 es_pendiente=0
 hash_esperado="$h"

 if [[ "$estado" == "DUPLICADO" ]]; then
  keeper=$(decodificar "$k64") || keeper=""
  if [[ -n "$keeper" ]]; then
   keeper_actual="$keeper"
   if [[ -n "${log_org_dest[$k64]:-}" ]]; then
    keeper_actual=$(decodificar "${log_org_dest[$k64]}") || keeper_actual="$keeper"
   fi
   if [[ ! -f "$keeper_actual" ]]; then
    printf 'KEEPER_FALTANTE\t%s\n' "$keeper_actual"
    ((keeper_faltante+=1))
   else
    kh=$(hash_archivo "$keeper_actual") || kh=""
    [[ "$kh" == "$h" ]] || { printf 'KEEPER_ALTERADO\t%s\n' "$keeper_actual"; ((alterados+=1)); }
   fi
  fi
  row="${log_dup_dest[$p64]:-}"
  if [[ -n "$row" ]]; then
   actual_path=$(decodificar "$row")
  else
   es_pendiente=1
  fi
 else
  row="${log_org_dest[$p64]:-}"
  if [[ -n "$row" ]]; then
   actual_path=$(decodificar "$row")
   [[ -n "${log_org_hash[$p64]:-}" ]] && hash_esperado="${log_org_hash[$p64]}"
  else
   es_pendiente=1
  fi
 fi

 if [[ ! -f "$actual_path" ]]; then
  printf 'FALTANTE\t%s\n' "$actual_path"
  ((faltantes+=1))
  continue
 fi

 got=$(hash_archivo "$actual_path") || got=""
 if [[ -z "$got" || ( "$hash_esperado" != "$HASH_OMITIDO" && "$got" != "$hash_esperado" ) ]]; then
  printf 'HASH_DISTINTO\t%s\n' "$actual_path"
  ((alterados+=1))
 elif [[ "$es_pendiente" -eq 1 ]]; then
  ((pendientes+=1))
 else
  ((ok+=1))
 fi
done < "$MANIFIESTO"

{
 printf 'VERIFICACION DE INTEGRIDAD - %s\n' "$(date)"
 printf 'Correctos (movidos): %s\nPendientes (en origen): %s\nFaltantes: %s\nHashes distintos: %s\nKeepers faltantes: %s\n' "$ok" "$pendientes" "$faltantes" "$alterados" "$keeper_faltante"
} > "$DIR_REPORTES/integridad.txt"

info "Correctos=$ok pendientes=$pendientes faltantes=$faltantes hashes_distintos=$alterados keepers_faltantes=$keeper_faltante"
[[ "$faltantes" -eq 0 && "$alterados" -eq 0 && "$keeper_faltante" -eq 0 ]]
