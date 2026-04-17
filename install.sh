#!/bin/bash
# =============================================================================
# install.sh — Installe le watchdog réseau dans cron
# =============================================================================

set -euo pipefail

WATCHDOG_DIR="$HOME/watchdog"
SCRIPT="$WATCHDOG_DIR/network-watchdog.sh"
CRON_LINE="*/10 * * * * $SCRIPT >> $WATCHDOG_DIR/watchdog.log 2>&1"
CONFIG="$WATCHDOG_DIR/config.conf"

echo "=== Installation du Network Watchdog ==="

# Vérification du mot de passe app configuré
if grep -q "VOTRE_MOT_DE_PASSE_APP_ICI" "$CONFIG"; then
    echo ""
    echo "ATTENTION : vous devez d'abord configurer votre mot de passe d'application Gmail."
    echo ""
    echo "  1. Activez la vérification en 2 étapes sur votre compte Google"
    echo "  2. Allez sur : https://myaccount.google.com/apppasswords"
    echo "  3. Créez un mot de passe pour 'Autre (Network Watchdog)'"
    echo "  4. Copiez le mot de passe dans : $CONFIG"
    echo "     (champ gmail_app_password)"
    echo ""
    read -rp "Appuyez sur Entrée une fois le mot de passe configuré, ou Ctrl+C pour annuler..."
fi

# Permissions
chmod 700 "$SCRIPT"
chmod 700 "$WATCHDOG_DIR/network-watchdog-mail.py"
chmod 600 "$CONFIG"

# Test envoi email
echo ""
echo "Test d'envoi d'email..."
if python3 "$WATCHDOG_DIR/network-watchdog-mail.py" \
    "[Watchdog $(hostname -s)] Installation réussie" \
    "Le watchdog réseau est installé et opérationnel sur $(hostname -s).

Il vérifiera la connectivité internet toutes les 10 minutes.
En cas de panne, il redémarrera le WiFi automatiquement et vous enverra un email dès que le réseau sera rétabli.

Log : $WATCHDOG_DIR/watchdog.log"; then
    echo "Email de test envoyé avec succès !"
else
    echo "Erreur lors de l'envoi de l'email. Vérifiez config.conf et relancez install.sh."
    exit 1
fi

# Test du ping (vérification que le script tourne bien)
echo ""
echo "Test de la surveillance réseau..."
bash "$SCRIPT"
echo "Script de surveillance OK."

# Ajout dans cron (évite les doublons)
echo ""
if crontab -l 2>/dev/null | grep -q "network-watchdog.sh"; then
    echo "Entrée cron déjà présente — aucune modification."
else
    (crontab -l 2>/dev/null; echo "$CRON_LINE") | crontab -
    echo "Cron configuré : vérification toutes les 10 minutes."
fi

echo ""
echo "=== Installation terminée ==="
echo ""
echo "  Script     : $SCRIPT"
echo "  Config     : $CONFIG"
echo "  Log        : $WATCHDOG_DIR/watchdog.log"
echo "  Cron       : */10 * * * *"
echo ""
echo "Commandes utiles :"
echo "  Voir le log      : tail -f $WATCHDOG_DIR/watchdog.log"
echo "  Voir le cron     : crontab -l"
echo "  Retirer le cron  : crontab -e  (supprimer la ligne network-watchdog)"
