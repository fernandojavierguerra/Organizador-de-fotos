#!/usr/bin/env bash
set -o nounset
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/comun.sh"
requisitos sha256sum base64 flock date
preparar_rutas
tomar_bloqueo
[[ -s "$MANIFIESTO" && -s "$COMPLETADO" ]] || error "La detección no está finalizada."

declare -A dup_dest=() org_dest=() org_hash=() pend_dup=() pend_org=()
if [[ -f "$LOG_DUP" ]]; then
    while IFS=$'\t' read -r tipo h p64 d64; do
        case "$tipo" in
            DUP) dup_dest["$p64"]="$d64" ;;
            PEND) pend_dup["$p64"]="$d64" ;;
        esac
    done < "$LOG_DUP"
fi
if [[ -f "$LOG_ORDEN" ]]; then
    while IFS=$'\t' read -r tipo h p64 d64; do
        case "$tipo" in
            ORG) org_dest["$p64"]="$d64"; org_hash["$p64"]="$h" ;;
            PEND) pend_org["$p64"]="$d64" ;;
        esac
    done < "$LOG_ORDEN"
fi

ok=0 pendientes=0 faltantes=0 alterados=0 keeper_faltante=0
reporte_tmp=$(mktemp "$DIR_REPORTES/integridad.XXXXXX") || error "No se pudo crear reporte"
{
printf 'VERIFICACION DE INTEGRIDAD - %s\n\n' "$(date)"
while IFS=$'\t' read -r h p64 k64 estado _; do
    [[ "$h" =~ ^[a-fA-F0-9]{64}$ ]] || continue
    original=$(decodificar "$p64") || { ((faltantes+=1)); printf 'RUTA_B64_INVALIDA\t%s\n' "$p64"; continue; }
    expected="$h"; actual_path="$original"; estado_operacion="EN_ORIGEN"
    if [[ "$estado" == "DUPLICADO" ]]; then
        if [[ -n "${dup_dest[$p64]:-}" ]]; then
            actual_path=$(decodificar "${dup_dest[$p64]}") || actual_path="$original"
            estado_operacion="DUPLICADO_MOVIDO"
        elif [[ -n "${pend_dup[$p64]:-}" ]]; then
            candidate=$(decodificar "${pend_dup[$p64]}") || candidate=""
            [[ -f "$candidate" && ! -f "$original" ]] && actual_path="$candidate"
            estado_operacion="PENDIENTE_RECUPERABLE"
        fi
        keeper=$(decodificar "$k64") || keeper=""
        if [[ -n "$keeper" ]]; then
            keeper_path="${org_dest[$(codificar "$keeper")]:-}"
            [[ -n "$keeper_path" ]] && keeper=$(decodificar "$keeper_path") || :
            if [[ ! -f "$keeper" ]]; then
                ((keeper_faltante+=1)); printf 'KEEPER_FALTANTE\t%s\n' "$keeper"
            else
                kh=$(hash_archivo "$keeper") || kh=""
                if [[ "$kh" != "$h" ]]; then ((alterados+=1)); printf 'KEEPER_ALTERADO\t%s\n' "$keeper"; fi
            fi
        fi
    elif [[ -n "${org_dest[$p64]:-}" ]]; then
        actual_path=$(decodificar "${org_dest[$p64]}") || actual_path="$original"
        estado_operacion="ORGANIZADO"
    elif [[ -n "${pend_org[$p64]:-}" ]]; then
        candidate=$(decodificar "${pend_org[$p64]}") || candidate=""
        [[ -f "$candidate" && ! -f "$original" ]] && actual_path="$candidate"
        estado_operacion="PENDIENTE_RECUPERABLE"
    fi

    if [[ ! -f "$actual_path" ]]; then
        ((faltantes+=1)); printf 'FALTANTE\t%s\n' "$actual_path"; continue
    fi
    got=$(hash_archivo "$actual_path") || got=""
    if [[ "$got" != "$expected" ]]; then
        ((alterados+=1)); printf 'HASH_DISTINTO\t%s\n' "$actual_path"
    elif [[ "$estado_operacion" == "PENDIENTE_RECUPERABLE" ]]; then
        ((pendientes+=1)); printf 'PENDIENTE_RECUPERABLE\t%s\n' "$actual_path"
    else
        ((ok+=1)); printf 'OK\t%s\n' "$actual_path"
    fi
done < "$MANIFIESTO"
printf '\nRESUMEN\nCorrectos: %s\nPendientes recuperables: %s\nFaltantes: %s\nHashes distintos: %s\nKeepers faltantes: %s\n' "$ok" "$pendientes" "$faltantes" "$alterados" "$keeper_faltante"
} > "$reporte_tmp"
mv -- "$reporte_tmp" "$DIR_REPORTES/integridad.txt"
cat "$DIR_REPORTES/integridad.txt" | tail -n 7
[[ "$faltantes" -eq 0 && "$alterados" -eq 0 && "$keeper_faltante" -eq 0 && "$pendientes" -eq 0 ]]
