#!/bin/bash
# Uebersicht aller Teilnehmer-Container
source "$(dirname "$0")/lib.sh"
HOST=${SERVER_IP}
printf '%-4s %-6s %-6s %-9s %-15s %-34s %-8s %-10s %-6s %-7s %s\n' TN CT Name Status IP "SchILD3 / Browser" MariaDB Konferenz WeNoM "RAM MB" SVWS
for n in $(seq 1 "$ANZAHL"); do
  id=$(tn_id "$n"); ip=$(tn_ip "$n"); ram=-
  if id_belegt "$id" && ! ist_schulungs_ct "$id"; then st=FREMD; svws=-
  elif ct_existiert "$id"; then
    st=$(pct status "$id" 2>/dev/null | awk '{print $2}')
    if [ "$st" = "running" ]; then
      ram=$(pct exec "$id" -- awk '/^MemTotal/ {t=$2} /^MemAvailable/ {a=$2} END {print int((t-a)/1024)}' /proc/meminfo 2>/dev/null || echo -)
    fi
    if curl -sk -o /dev/null --max-time 3 "https://$ip:8443/"; then svws=bereit; else svws=-; fi
  else st=fehlt; svws=-; fi
  printf '%-4s %-6s %-6s %-9s %-15s %-34s %-8s %-10s %-6s %-7s %s\n' "$n" "$id" "$(tn_name "$n")" "$st" "$ip" \
    "https://$HOST:$(tn_svws_port "$n")" "$(tn_db_port "$n")" "$(tn_konf_port "$n")" "$(tn_wenom_port "$n")" "$ram" "$svws"
done
