#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Envoi d'email via SMTP Gmail pour le watchdog réseau.
Lit les credentials depuis ~/watchdog/config.conf
"""

import smtplib
import sys
import configparser
import os
import locale
from email.mime.text import MIMEText
from email.mime.multipart import MIMEMultipart
from datetime import datetime

# Forcer UTF-8 indépendamment de la locale système
if sys.stdout.encoding != 'utf-8':
    sys.stdout.reconfigure(encoding='utf-8')
if sys.stderr.encoding != 'utf-8':
    sys.stderr.reconfigure(encoding='utf-8')

CONFIG_FILE = os.path.expanduser("~/watchdog/config.conf")


def load_config():
    config = configparser.ConfigParser()
    config.read(CONFIG_FILE)
    return config["email"]


def send_email(subject, body):
    cfg = load_config()
    sender = cfg["gmail_address"]
    password = cfg["gmail_app_password"]
    recipient = cfg["recipient"]

    msg = MIMEMultipart("alternative")
    msg["Subject"] = subject
    msg["From"] = f"Network Watchdog <{sender}>"
    msg["To"] = recipient

    msg.attach(MIMEText(body, "plain", "utf-8"))

    with smtplib.SMTP_SSL("smtp.gmail.com", 465) as smtp:
        smtp.login(sender, password)
        smtp.sendmail(sender, recipient, msg.as_string())


if __name__ == "__main__":
    if len(sys.argv) < 3:
        print("Usage: network-watchdog-mail.py <subject> <body>")
        sys.exit(1)
    subject = sys.argv[1]
    body = sys.argv[2]
    try:
        send_email(subject, body)
        print(f"[{datetime.now():%Y-%m-%d %H:%M:%S}] Email envoyé : {subject}")
    except Exception as e:
        print(f"[{datetime.now():%Y-%m-%d %H:%M:%S}] Erreur email : {e}", file=sys.stderr)
        sys.exit(1)
