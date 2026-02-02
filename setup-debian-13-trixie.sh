#!/bin/bash

# ==============================================================================
# AUTOMATED MAIL SERVER INSTALLER FOR GCP E2-MICRO (PostgreSQL Edition)
# Designed for Debian 13 (Trixie)
# ==============================================================================

set -e

# ------------------------------------------------------------------------------
# 0. INITIALIZATION & SAFETY CHECKS
# ------------------------------------------------------------------------------

# Visual Feedback Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Checkpoint file location
CHECKPOINT_FILE="/var/lib/mail-setup/checkpoint"
CONFIG_FILE="/var/lib/mail-setup/config"

# Root Check
if [[ $EUID -ne 0 ]]; then
  echo -e "${RED}CRITICAL ERROR: Please run as root.${NC}"
  exit 1
fi

# ------------------------------------------------------------------------------
# COMMAND-LINE ARGUMENT PARSING
# ------------------------------------------------------------------------------
usage() {
    cat << EOF
Usage: $0 [OPTIONS]

Automated mail server installer for GCP e2-micro instances.

Options:
    -d, --domain          Primary domain (e.g., example.com)
    -H, --hostname        Mail hostname (e.g., mail.example.com)
    -M, --mailbox-subdomain Mailbox subdomain (e.g., webmail)
    -l, --mailgun-login   Mailgun SMTP login
    -p, --mailgun-pass    Mailgun SMTP password
    -m, --mailgun-domain  Mailgun SMTP domain (default: smtp.mailgun.org)
    --db-root-pass        PostgreSQL root password
    --db-postfix-pass     Postfix DB user password
    --db-roundcube-pass   Roundcube DB user password
    -h, --help            Show this help message

If options are not provided, the script will prompt for values interactively.

Example (non-interactive):
    $0 -d example.com -H mail.example.com -M webmail -l postmaster@mg.example.com \\
       -p 'mailgun_password' --db-root-pass 'rootpass' \\
       --db-postfix-pass 'postfixpass' --db-roundcube-pass 'rcpass'

EOF
    exit 0
}

# Parse command-line arguments
CLI_DOMAIN=""
CLI_HOSTNAME=""
CLI_MAILBOX_SUBDOMAIN=""
CLI_MAILGUN_LOGIN=""
CLI_MAILGUN_PASSWORD=""
CLI_MAILGUN_DOMAIN=""
CLI_DB_ROOT_PASS=""
CLI_DB_POSTFIX_PASS=""
CLI_DB_ROUNDCUBE_PASS=""

while [[ $# -gt 0 ]]; do
    case $1 in
        -d|--domain)
            CLI_DOMAIN="$2"
            shift 2
            ;;
        -H|--hostname)
            CLI_HOSTNAME="$2"
            shift 2
            ;;
        -M|--mailbox-subdomain)
            CLI_MAILBOX_SUBDOMAIN="$2"
            shift 2
            ;;
        -l|--mailgun-login)
            CLI_MAILGUN_LOGIN="$2"
            shift 2
            ;;
        -p|--mailgun-pass)
            CLI_MAILGUN_PASSWORD="$2"
            shift 2
            ;;
        -m|--mailgun-domain)
            CLI_MAILGUN_DOMAIN="$2"
            shift 2
            ;;
        --db-root-pass)
            CLI_DB_ROOT_PASS="$2"
            shift 2
            ;;
        --db-postfix-pass)
            CLI_DB_POSTFIX_PASS="$2"
            shift 2
            ;;
        --db-roundcube-pass)
            CLI_DB_ROUNDCUBE_PASS="$2"
            shift 2
            ;;
        -h|--help)
            usage
            ;;
        *)
            echo -e "${RED}Unknown option: $1${NC}"
            usage
            ;;
    esac
done

# Check if all required CLI arguments are provided for non-interactive mode
NON_INTERACTIVE="false"
if [ -n "$CLI_DOMAIN" ] && [ -n "$CLI_HOSTNAME" ] && [ -n "$CLI_MAILGUN_LOGIN" ] && \
   [ -n "$CLI_MAILGUN_PASSWORD" ] && [ -n "$CLI_DB_ROOT_PASS" ] && \
   [ -n "$CLI_DB_POSTFIX_PASS" ] && [ -n "$CLI_DB_ROUNDCUBE_PASS" ]; then
    NON_INTERACTIVE="true"
    DOMAIN="$CLI_DOMAIN"
    HOSTNAME="$CLI_HOSTNAME"
    MAILBOX_SUBDOMAIN="${CLI_MAILBOX_SUBDOMAIN:-webmail}"
    MAILGUN_LOGIN="$CLI_MAILGUN_LOGIN"
    MAILGUN_PASSWORD="$CLI_MAILGUN_PASSWORD"
    MAILGUN_DOMAIN="${CLI_MAILGUN_DOMAIN:-smtp.mailgun.org}"
    DB_ROOT_PASS="$CLI_DB_ROOT_PASS"
    DB_POSTFIX_PASS="$CLI_DB_POSTFIX_PASS"
    DB_ROUNDCUBE_PASS="$CLI_DB_ROUNDCUBE_PASS"
    echo -e "${GREEN}>> Running in non-interactive mode with provided arguments.${NC}"
fi

# Create checkpoint directory
mkdir -p /var/lib/mail-setup

# Checkpoint functions
checkpoint_completed() {
    local step="$1"
    grep -qxF "$step" "$CHECKPOINT_FILE" 2>/dev/null
}

mark_checkpoint() {
    local step="$1"
    echo "$step" >> "$CHECKPOINT_FILE"
    echo -e "${GREEN}>> Checkpoint saved: $step${NC}"
}

skip_if_done() {
    local step="$1"
    if checkpoint_completed "$step"; then
        echo -e "${GREEN}>> Skipping (already completed): $step${NC}"
        return 0
    fi
    return 1
}

save_config() {
    cat > "$CONFIG_FILE" <<EOF
DOMAIN="$DOMAIN"
HOSTNAME="$HOSTNAME"
MAILBOX_SUBDOMAIN="$MAILBOX_SUBDOMAIN"
MAILGUN_LOGIN="$MAILGUN_LOGIN"
MAILGUN_PASSWORD="$MAILGUN_PASSWORD"
MAILGUN_DOMAIN="$MAILGUN_DOMAIN"
DB_ROOT_PASS="$DB_ROOT_PASS"
DB_POSTFIX_PASS="$DB_POSTFIX_PASS"
DB_ROUNDCUBE_PASS="$DB_ROUNDCUBE_PASS"
DB_POSTFIX_USER="$DB_POSTFIX_USER"
DB_ROUNDCUBE_USER="$DB_ROUNDCUBE_USER"
POSTFIXADMIN_PATH="$POSTFIXADMIN_PATH"
POSTFIXADMIN_SETUP_PASSWORD="$POSTFIXADMIN_SETUP_PASSWORD"
POSTFIXADMIN_SETUP_HASH='$POSTFIXADMIN_SETUP_HASH'
EOF
    chmod 600 "$CONFIG_FILE"
}

load_config() {
    if [ -f "$CONFIG_FILE" ]; then
        source "$CONFIG_FILE"
        return 0
    fi
    return 1
}

# ------------------------------------------------------------------------------
# 1. USER CONFIGURATION INPUTS
# ------------------------------------------------------------------------------
if [ "$NON_INTERACTIVE" = "true" ]; then
    echo -e "${GREEN}>> Using command-line provided configuration:${NC}"
    echo -e "   Domain: $DOMAIN"
    echo -e "   Hostname: $HOSTNAME"
    echo -e "   Mailbox Subdomain: $MAILBOX_SUBDOMAIN"
    echo -e "   Mailgun Login: $MAILGUN_LOGIN"
    echo -e "   Mailgun Domain: $MAILGUN_DOMAIN"
    save_config
elif load_config; then
    echo -e "${GREEN}>> Found existing configuration. Using saved values.${NC}"
    echo -e "   Domain: $DOMAIN"
    echo -e "   Hostname: $HOSTNAME"
    echo -e "   Mailbox Subdomain: $MAILBOX_SUBDOMAIN"
    echo -e "   Mailgun Login: $MAILGUN_LOGIN"
    echo -e "   Mailgun Domain: $MAILGUN_DOMAIN"
    read -p "Use these settings? (Y/n): " USE_SAVED
    if [[ "$USE_SAVED" =~ ^[Nn] ]]; then
        rm -f "$CONFIG_FILE" "$CHECKPOINT_FILE"
        echo -e "${YELLOW}>> Configuration cleared. Starting fresh.${NC}"
    fi
fi

if [ "$NON_INTERACTIVE" != "true" ] && ! load_config; then
    echo -e "${YELLOW}>> Configuration Parameters Required:${NC}"
    read -p "1. Primary Domain (e.g., example.com): " DOMAIN
    read -p "2. Mail Hostname (e.g., mail.example.com): " HOSTNAME
    read -p "3. Mailbox Subdomain (e.g., webmail) [webmail]: " MAILBOX_SUBDOMAIN
    MAILBOX_SUBDOMAIN=${MAILBOX_SUBDOMAIN:-webmail}
    read -p "4. Mailgun SMTP Login (e.g., postmaster@mg.example.com): " MAILGUN_LOGIN
    read -s -p "5. Mailgun SMTP Password: " MAILGUN_PASSWORD
    echo ""
    read -p "6. Mailgun SMTP Domain (smtp.mailgun.org for US, smtp.eu.mailgun.org for EU): " MAILGUN_DOMAIN
    MAILGUN_DOMAIN=${MAILGUN_DOMAIN:-smtp.mailgun.org}
    read -s -p "7. Create PostgreSQL 'postgres' Root Password: " DB_ROOT_PASS
    echo ""
    read -s -p "8. Create 'postfix' DB User Password: " DB_POSTFIX_PASS
    echo ""
    read -s -p "9. Create 'roundcube' DB User Password: " DB_ROUNDCUBE_PASS
    echo ""
    save_config
fi

# ------------------------------------------------------------------------------
# 1b. GENERATE SECRETS
# ------------------------------------------------------------------------------
if [ -z "$DB_POSTFIX_USER" ]; then
    SUFFIX=$(openssl rand -hex 4)
    DB_POSTFIX_USER="postfix_$SUFFIX"
fi
if [ -z "$DB_ROUNDCUBE_USER" ]; then
    SUFFIX=$(openssl rand -hex 4)
    DB_ROUNDCUBE_USER="roundcube_$SUFFIX"
fi
if [ -z "$POSTFIXADMIN_PATH" ]; then
    POSTFIXADMIN_PATH=$(openssl rand -base64 12 | tr -dc 'a-zA-Z0-9')
fi
if [ -z "$POSTFIXADMIN_SETUP_PASSWORD" ]; then
    POSTFIXADMIN_SETUP_PASSWORD=$(openssl rand -base64 12)
fi

# Save config again with generated secrets
save_config

# Derived variables
MAILBOX_FQDN="${MAILBOX_SUBDOMAIN}.${DOMAIN}"


# ------------------------------------------------------------------------------
# 2. SYSTEM HARDENING & SWAP ALLOCATION
# ------------------------------------------------------------------------------
if ! skip_if_done "system_setup"; then
    echo -e "${YELLOW}>> Configuring System hostname and swap...${NC}"
    hostnamectl set-hostname "$HOSTNAME"
    
    # Only add to hosts if not already present
    if ! grep -q "$HOSTNAME" /etc/hosts; then
        echo "127.0.0.1 localhost $HOSTNAME" >> /etc/hosts
    fi

    # Create 2GB Swap for e2-micro stability
    if [ ! -f /swapfile ]; then
        fallocate -l 2G /swapfile
        chmod 600 /swapfile
        mkswap /swapfile
        swapon /swapfile
        echo '/swapfile none swap sw 0 0' >> /etc/fstab
    fi

    mark_checkpoint "system_setup"
fi

# ------------------------------------------------------------------------------
# 2b. PACKAGE UPDATES
# ------------------------------------------------------------------------------
if ! skip_if_done "package_updates"; then
    echo -e "${YELLOW}>> Updating system packages...${NC}"
    
    # Hold problematic packages on GCP
    apt-mark hold google-cloud-cli 2>/dev/null || true
    apt-mark hold google-cloud-cli-anthoscli 2>/dev/null || true

    apt-get update && apt-get upgrade -y

    mark_checkpoint "package_updates"
fi

# ------------------------------------------------------------------------------
# 2c. BASE PACKAGES
# ------------------------------------------------------------------------------
if ! skip_if_done "base_packages"; then
    echo -e "${YELLOW}>> Installing base packages...${NC}"
    apt-get install -y git nano wget curl unzip gnupg2 dnsutils acl certbot python3-certbot-nginx bc

    mark_checkpoint "base_packages"
fi

# ------------------------------------------------------------------------------
# 3. POSTGRESQL DEPLOYMENT
# ------------------------------------------------------------------------------
if ! skip_if_done "postgresql_install"; then
    echo -e "${YELLOW}>> Installing PostgreSQL...${NC}"
    apt-get install -y postgresql postgresql-contrib

    # Ensure PostgreSQL listens only on localhost
    # Default is usually localhost, but we enforce it
    sed -i "s/#listen_addresses = 'localhost'/listen_addresses = 'localhost'/" /etc/postgresql/*/main/postgresql.conf
    # If it was set to *, change it back to localhost
    sed -i "s/listen_addresses = '*'/listen_addresses = 'localhost'/" /etc/postgresql/*/main/postgresql.conf
    
    systemctl restart postgresql

    mark_checkpoint "postgresql_install"
fi

if ! skip_if_done "postgresql_setup"; then
    echo -e "${YELLOW}>> Configuring PostgreSQL databases and users...${NC}"
    
    # Set postgres password and create databases/users (ignore errors if already exist)
    sudo -u postgres psql -c "ALTER USER postgres WITH PASSWORD '$DB_ROOT_PASS';" || true
    sudo -u postgres psql -c "CREATE USER $DB_POSTFIX_USER WITH PASSWORD '$DB_POSTFIX_PASS';" 2>/dev/null || \
        sudo -u postgres psql -c "ALTER USER $DB_POSTFIX_USER WITH PASSWORD '$DB_POSTFIX_PASS';"
    sudo -u postgres psql -c "CREATE DATABASE postfix OWNER $DB_POSTFIX_USER;" 2>/dev/null || true
    sudo -u postgres psql -c "CREATE USER $DB_ROUNDCUBE_USER WITH PASSWORD '$DB_ROUNDCUBE_PASS';" 2>/dev/null || \
        sudo -u postgres psql -c "ALTER USER $DB_ROUNDCUBE_USER WITH PASSWORD '$DB_ROUNDCUBE_PASS';"
    sudo -u postgres psql -c "CREATE DATABASE roundcube OWNER $DB_ROUNDCUBE_USER;" 2>/dev/null || true

    mark_checkpoint "postgresql_setup"
fi

# ------------------------------------------------------------------------------
# 4. MAIL STACK INSTALLATION
# ------------------------------------------------------------------------------
if ! skip_if_done "mail_stack_install"; then
    echo -e "${YELLOW}>> Installing Postfix and Dovecot (PGSQL modules)...${NC}"
    echo "postfix postfix/main_mailer_type string 'No configuration'" | debconf-set-selections

    # Base packages (php-imap may not be available on Debian Trixie)
    # Include php-mysql and php-sqlite3 for PostfixAdmin composer dependencies
    apt-get install -y postfix postfix-pgsql dovecot-core dovecot-imapd dovecot-lmtpd \
    dovecot-pgsql dovecot-sieve nginx php-fpm php-pgsql php-mbstring \
    php-xml php-intl php-curl php-zip php-gd php-mysql php-sqlite3

    mark_checkpoint "mail_stack_install"
fi

if ! skip_if_done "php_imap_install"; then
    echo -e "${YELLOW}>> Checking PHP IMAP extension availability...${NC}"
    
    # Note: php-imap and libc-client2007e-dev are not available in Debian Trixie
    # Roundcube works without php-imap - it's only needed for some optional features
    # like server-side threading and advanced IMAP operations
    
    echo -e "${YELLOW}>> php-imap is not available in Debian Trixie repositories.${NC}"
    echo -e "${YELLOW}>> Roundcube will work without it (some advanced features disabled).${NC}"
    echo -e "${GREEN}>> Skipping php-imap installation.${NC}"

    mark_checkpoint "php_imap_install"
fi

# ------------------------------------------------------------------------------
# 4b. COMPOSER INSTALLATION (for Laravel/PostfixAdmin)
# ------------------------------------------------------------------------------
if ! skip_if_done "composer_install"; then
    echo -e "${YELLOW}>> Installing Composer globally...${NC}"
    
    # Download and install Composer
    EXPECTED_CHECKSUM="$(php -r 'copy("https://composer.github.io/installer.sig", "php://stdout");')"
    php -r "copy('https://getcomposer.org/installer', 'composer-setup.php');"
    ACTUAL_CHECKSUM="$(php -r "echo hash_file('sha384', 'composer-setup.php');")"
    
    if [ "$EXPECTED_CHECKSUM" != "$ACTUAL_CHECKSUM" ]; then
        echo -e "${RED}ERROR: Invalid Composer installer checksum${NC}"
        rm composer-setup.php
        exit 1
    fi
    
    php composer-setup.php --install-dir=/usr/local/bin --filename=composer
    rm composer-setup.php
    
    # Verify installation
    composer --version
    echo -e "${GREEN}>> Composer installed successfully${NC}"

    mark_checkpoint "composer_install"
fi

# ------------------------------------------------------------------------------
# 5. SSL CERTIFICATES
# ------------------------------------------------------------------------------
# Calculate mailbox hostname for SSL certificate

if ! skip_if_done "ssl_certificate"; then
    echo -e "${YELLOW}>> Obtaining SSL Certificate for $HOSTNAME...${NC}"
    
    # Check if certificate already exists
    if [ -d "/etc/letsencrypt/live/$HOSTNAME" ]; then
        echo -e "${GREEN}>> SSL certificate already exists for $HOSTNAME${NC}"
    else
        systemctl stop nginx || true
        certbot certonly --standalone -d "$HOSTNAME" --email "admin@$DOMAIN" --agree-tos --non-interactive
        systemctl start nginx || true
    fi

    mark_checkpoint "ssl_certificate"
fi

if ! skip_if_done "ssl_certificate_mailbox"; then
    echo -e "${YELLOW}>> Obtaining SSL Certificate for $MAILBOX_FQDN...${NC}"
    
    # Check if certificate already exists for mailbox hostname
    if [ -d "/etc/letsencrypt/live/$MAILBOX_FQDN" ]; then
        echo -e "${GREEN}>> SSL certificate already exists for $MAILBOX_FQDN${NC}"
    else
        systemctl stop nginx || true
        certbot certonly --standalone -d "$MAILBOX_FQDN" --email "admin@$DOMAIN" --agree-tos --non-interactive
        systemctl start nginx || true
    fi

    mark_checkpoint "ssl_certificate_mailbox"
fi

# ------------------------------------------------------------------------------
# 6. POSTFIX CONFIGURATION
# ------------------------------------------------------------------------------
if ! skip_if_done "postfix_config"; then
    echo -e "${YELLOW}>> Configuring Postfix...${NC}"

    cat > /etc/postfix/main.cf <<EOF
myhostname = $HOSTNAME
myorigin = /etc/mailname
mydestination = localhost
relayhost = [$MAILGUN_DOMAIN]:587

# TLS Settings
smtpd_tls_cert_file = /etc/letsencrypt/live/$HOSTNAME/fullchain.pem
smtpd_tls_key_file = /etc/letsencrypt/live/$HOSTNAME/privkey.pem
smtpd_tls_security_level = may
smtp_tls_security_level = encrypt
smtpd_tls_auth_only = yes
smtpd_tls_mandatory_protocols =!SSLv2,!SSLv3,!TLSv1,!TLSv1.1
smtpd_tls_protocols =!SSLv2,!SSLv3,!TLSv1,!TLSv1.1

# SASL Relay (Mailgun)
smtp_sasl_auth_enable = yes
smtp_sasl_password_maps = hash:/etc/postfix/sasl_passwd
smtp_sasl_security_options = noanonymous

# Virtual Domains and Users (PostgreSQL)
virtual_transport = lmtp:unix:private/dovecot-lmtp
virtual_mailbox_domains = pgsql:/etc/postfix/pgsql_virtual_domains_maps.cf
virtual_mailbox_maps = pgsql:/etc/postfix/pgsql_virtual_mailbox_maps.cf
virtual_alias_maps = pgsql:/etc/postfix/pgsql_virtual_alias_maps.cf
virtual_mailbox_base = /var/vmail
virtual_minimum_uid = 2000
virtual_uid_maps = static:2000
virtual_gid_maps = static:2000

# Dovecot Auth Integration
smtpd_sasl_type = dovecot
smtpd_sasl_path = private/auth
smtpd_sasl_auth_enable = yes
smtpd_recipient_restrictions = permit_mynetworks, permit_sasl_authenticated, reject_unauth_destination

# Milter support for Rspamd
smtpd_milters = inet:127.0.0.1:11332
non_smtpd_milters = inet:127.0.0.1:11332
milter_protocol = 6
EOF

    # Mailname
    echo "$HOSTNAME" > /etc/mailname

    # Mailgun Auth Map
    echo "[$MAILGUN_DOMAIN]:587 $MAILGUN_LOGIN:$MAILGUN_PASSWORD" > /etc/postfix/sasl_passwd
    postmap /etc/postfix/sasl_passwd
    chmod 600 /etc/postfix/sasl_passwd

    # PostgreSQL Map Files
    cat > /etc/postfix/pgsql_virtual_domains_maps.cf <<EOF
user = $DB_POSTFIX_USER
password = $DB_POSTFIX_PASS
hosts = 127.0.0.1
dbname = postfix
query = SELECT domain FROM domain WHERE domain='%s' AND active = '1'
EOF

    cat > /etc/postfix/pgsql_virtual_mailbox_maps.cf <<EOF
user = $DB_POSTFIX_USER
password = $DB_POSTFIX_PASS
hosts = 127.0.0.1
dbname = postfix
query = SELECT maildir FROM mailbox WHERE username='%s' AND active = '1'
EOF

    cat > /etc/postfix/pgsql_virtual_alias_maps.cf <<EOF
user = $DB_POSTFIX_USER
password = $DB_POSTFIX_PASS
hosts = 127.0.0.1
dbname = postfix
query = SELECT goto FROM alias WHERE address='%s' AND active = '1'
EOF

    # Create Vmail User
    if ! id -u vmail &>/dev/null; then
        adduser vmail --system --group --uid 2000 --disabled-login --no-create-home
    fi

    mkdir -p /var/vmail
    chown -R vmail:vmail /var/vmail

    # Enable submission ports in master.cf
    sed -i 's/^#submission/submission/' /etc/postfix/master.cf
    sed -i 's/^#smtps/smtps/' /etc/postfix/master.cf

    mark_checkpoint "postfix_config"
fi

# ------------------------------------------------------------------------------
# 7. DOVECOT CONFIGURATION
# ------------------------------------------------------------------------------
if ! skip_if_done "dovecot_config"; then
    echo -e "${YELLOW}>> Configuring Dovecot 2.4 (Debian Trixie)...${NC}"

    # Dovecot 2.4 requires dovecot_config_version in dovecot.conf
    # Add it if not present
    if ! grep -q "^dovecot_config_version" /etc/dovecot/dovecot.conf 2>/dev/null; then
        # Add at the beginning of dovecot.conf
        sed -i '1i dovecot_config_version = 2.4' /etc/dovecot/dovecot.conf
    fi

    # Configure basic Dovecot settings - use new Dovecot 2.4 variable syntax
    # Note: %d and %n are replaced with %{user | domain} and %{user | username} in 2.4
    sed -i 's#mail_location = mbox:~/mail:INBOX=/var/mail/%u#mail_location = maildir:/var/vmail/%{user | domain}/%{user | username}#' /etc/dovecot/conf.d/10-mail.conf
    sed -i 's/^#mail_uid =/mail_uid = 2000/' /etc/dovecot/conf.d/10-mail.conf
    sed -i 's/^#mail_gid =/mail_gid = 2000/' /etc/dovecot/conf.d/10-mail.conf

    # Remove problematic auth_username_format from 20-lmtp.conf
    sed -i '/auth_username_format/d' /etc/dovecot/conf.d/20-lmtp.conf

    sed -i 's/^#disable_plaintext_auth = yes/disable_plaintext_auth = yes/' /etc/dovecot/conf.d/10-auth.conf
    sed -i 's/auth_mechanisms = plain/auth_mechanisms = plain login/' /etc/dovecot/conf.d/10-auth.conf
    sed -i 's/!include auth-system.conf.ext/#!include auth-system.conf.ext/' /etc/dovecot/conf.d/10-auth.conf
    sed -i 's/#!include auth-sql.conf.ext/!include auth-sql.conf.ext/' /etc/dovecot/conf.d/10-auth.conf

    # Configure SSL - enable SSL and set certificate paths
    # First, enable SSL (change 'ssl = yes' to 'ssl = required' for mandatory encryption)
    sed -i 's/^#ssl = yes/ssl = required/' /etc/dovecot/conf.d/10-ssl.conf
    sed -i 's/^ssl = yes/ssl = required/' /etc/dovecot/conf.d/10-ssl.conf
    
    # Set SSL certificate paths
    # Support for older Dovecot versions
    sed -i "s|^ssl_cert = .*|ssl_cert = /etc/letsencrypt/live/$HOSTNAME/fullchain.pem|" /etc/dovecot/conf.d/10-ssl.conf
    sed -i "s|^#ssl_cert = .*|ssl_cert = /etc/letsencrypt/live/$HOSTNAME/fullchain.pem|" /etc/dovecot/conf.d/10-ssl.conf
    sed -i "s|^ssl_key = .*|ssl_key = /etc/letsencrypt/live/$HOSTNAME/privkey.pem|" /etc/dovecot/conf.d/10-ssl.conf
    sed -i "s|^#ssl_key = .*|ssl_key = /etc/letsencrypt/live/$HOSTNAME/privkey.pem|" /etc/dovecot/conf.d/10-ssl.conf

    # Support for newer Dovecot versions (e.g. 2.4+)
    sed -i "s|^ssl_server_cert_file = .*|ssl_server_cert_file = /etc/letsencrypt/live/$HOSTNAME/fullchain.pem|" /etc/dovecot/conf.d/10-ssl.conf
    sed -i "s|^#ssl_server_cert_file = .*|ssl_server_cert_file = /etc/letsencrypt/live/$HOSTNAME/fullchain.pem|" /etc/dovecot/conf.d/10-ssl.conf
    sed -i "s|^ssl_server_key_file = .*|ssl_server_key_file = /etc/letsencrypt/live/$HOSTNAME/privkey.pem|" /etc/dovecot/conf.d/10-ssl.conf
    sed -i "s|^#ssl_server_key_file = .*|ssl_server_key_file = /etc/letsencrypt/live/$HOSTNAME/privkey.pem|" /etc/dovecot/conf.d/10-ssl.conf

    # PostgreSQL config for Dovecot - using Dovecot 2.4 variable syntax
    # Placing configuration directly in auth-sql.conf.ext as dovecot-sql.conf.ext is obsolete
    cat > /etc/dovecot/conf.d/auth-sql.conf.ext <<EOF
sql_driver = pgsql

pgsql localhost {
  parameters {
    user = $DB_POSTFIX_USER
    # You can also set up non-password authentication by modifying PostgreSQL's
    # pg_hba.conf
    password = $DB_POSTFIX_PASS
    dbname = postfix
  }
}

passdb sql {
  query = SELECT username, domain, password \\
    FROM mailbox \\
    WHERE username = '%{user | lower}' AND active = '1'
}
userdb sql {
  query = SELECT username, '/var/vmail/' ||  maildir as home, 2000 as uid, 2000 as gid \\
    FROM mailbox \\
    WHERE username = '%{user | lower}' AND active = '1'
  # For using doveadm -A:
  iterate_query = SELECT username FROM mailbox WHERE active = TRUE
}
EOF
    chmod 600 /etc/dovecot/conf.d/auth-sql.conf.ext

    # Ensure Postfix private directory exists for Dovecot sockets
    mkdir -p /var/spool/postfix/private
    chown postfix:postfix /var/spool/postfix/private
    chmod 755 /var/spool/postfix/private

    # Create custom Dovecot config for Postfix integration and IMAPS listener (Dovecot 2.4)
    cat > /etc/dovecot/conf.d/10-master-local.conf <<EOF
# Local overrides for Postfix integration and IMAPS (Dovecot 2.4)

# IMAP service - enable both plain (143) and SSL (993) ports
service imap-login {
  inet_listener imap {
    port = 143
  }
  inet_listener imaps {
    port = 993
    ssl = yes
  }
}

service lmtp {
  unix_listener /var/spool/postfix/private/dovecot-lmtp {
    mode = 0600
    user = postfix
    group = postfix
  }
}

service auth {
  unix_listener /var/spool/postfix/private/auth {
    mode = 0666
    user = postfix
    group = postfix
  }
}
EOF

    mark_checkpoint "dovecot_config"
fi

# ------------------------------------------------------------------------------
# 8. APPS INSTALLATION (PostfixAdmin & Roundcube)
# ------------------------------------------------------------------------------
if ! skip_if_done "postfixadmin_install"; then
    echo -e "${YELLOW}>> Setting up PostfixAdmin 4.0.1...${NC}"
    
    POSTFIXADMIN_INSTALL_DIR="/usr/local/postfixadmin"
    POSTFIXADMIN_PUBLIC_LINK="/var/www/postfixadmin"
    
    if [ ! -d "$POSTFIXADMIN_INSTALL_DIR" ] || [ ! -f "$POSTFIXADMIN_INSTALL_DIR/config.local.php" ]; then
        # Create installation directory
        mkdir -p "$POSTFIXADMIN_INSTALL_DIR"
        cd "$POSTFIXADMIN_INSTALL_DIR"
        
        # Download PostfixAdmin 4.0.1 source
        echo -e "${YELLOW}>> Downloading PostfixAdmin 4.0.1...${NC}"
        wget -O pfa.tgz https://github.com/postfixadmin/postfixadmin/archive/postfixadmin-4.0.1.tar.gz
        tar -xf pfa.tgz --strip-components=1
        rm -f pfa.tgz
        
        # Install dependencies using Composer
        echo -e "${YELLOW}>> Installing PostfixAdmin dependencies via Composer...${NC}"
        composer install --no-dev --optimize-autoloader
        
        # Set proper ownership for the installation
        chown -R root:www-data "$POSTFIXADMIN_INSTALL_DIR"
        chmod -R 750 "$POSTFIXADMIN_INSTALL_DIR"
        
        # Create templates_c directory for Smarty (must be writable by webserver)
        mkdir -p templates_c
        chown www-data:www-data templates_c
        chmod 770 templates_c
        
        # Create symlink for nginx to access public directory
        echo -e "${YELLOW}>> Creating symlink for nginx access...${NC}"
        rm -rf "$POSTFIXADMIN_PUBLIC_LINK"
        ln -sf "$POSTFIXADMIN_INSTALL_DIR/public" "$POSTFIXADMIN_PUBLIC_LINK"
        
        # Generate setup password hash
        if [ -z "$POSTFIXADMIN_SETUP_HASH" ]; then
             POSTFIXADMIN_SETUP_HASH=$(php -r "echo password_hash('$POSTFIXADMIN_SETUP_PASSWORD', PASSWORD_DEFAULT);")
        fi

        # Create configuration file
        cat > config.local.php <<EOF
<?php
\$CONF['configured'] = true;
\$CONF['setup_password'] = '$POSTFIXADMIN_SETUP_HASH';
\$CONF['database_type'] = 'pgsql';
\$CONF['database_host'] = 'localhost';
\$CONF['database_user'] = '$DB_POSTFIX_USER';
\$CONF['database_password'] = '$DB_POSTFIX_PASS';
\$CONF['database_name'] = 'postfix';
\$CONF['encrypt'] = 'dovecot:SHA512-CRYPT';

// Domain configuration
\$CONF['admin_email'] = 'admin@$DOMAIN';
\$CONF['default_aliases'] = array(
    'abuse'      => 'admin@$DOMAIN',
    'hostmaster' => 'admin@$DOMAIN',
    'postmaster' => 'admin@$DOMAIN',
    'webmaster'  => 'admin@$DOMAIN'
);

// Mailbox path configuration (domain/username format for Dovecot)
\$CONF['domain_path'] = 'YES';
\$CONF['domain_in_mailbox'] = 'NO';

// SMTP server for sending emails
\$CONF['smtp_server'] = 'localhost';
\$CONF['smtp_port'] = '25';

// Footer link
\$CONF['footer_text'] = 'Return to $HOSTNAME';
\$CONF['footer_link'] = 'https://$HOSTNAME';
?>
EOF
        chown root:www-data config.local.php
        chmod 640 config.local.php
        
        echo -e "${GREEN}>> PostfixAdmin installed to $POSTFIXADMIN_INSTALL_DIR${NC}"
        echo -e "${GREEN}>> Public directory symlinked to $POSTFIXADMIN_PUBLIC_LINK${NC}"
    fi

    mark_checkpoint "postfixadmin_install"
fi

if ! skip_if_done "roundcube_install"; then
    echo -e "${YELLOW}>> Setting up Roundcube 1.6.12...${NC}"
    
    if [ ! -d "/var/www/mail" ] || [ ! -f "/var/www/mail/config/config.inc.php" ]; then
        mkdir -p /var/www/mail
        cd /var/www/mail
        wget -O rc.tgz https://github.com/roundcube/roundcubemail/releases/download/1.6.12/roundcubemail-1.6.12-complete.tar.gz
        tar -xf rc.tgz --strip-components=1
        rm -f rc.tgz
        chown -R www-data:www-data /var/www/mail/

        # Import Roundcube PostgreSQL Schema
        sudo -u postgres psql -d roundcube -f /var/www/mail/SQL/postgres.initial.sql 2>/dev/null || true

        # Grant permissions to roundcube user on all tables and sequences
        # (Schema is imported as postgres user, so tables are owned by postgres)
        sudo -u postgres psql -d roundcube -c "GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO roundcube;"
        sudo -u postgres psql -d roundcube -c "GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO roundcube;"

        DES_KEY=$(openssl rand -base64 24)
        cat > /var/www/mail/config/config.inc.php <<EOF
<?php
\$config['db_dsnw'] = 'pgsql://$DB_ROUNDCUBE_USER:$DB_ROUNDCUBE_PASS@localhost/roundcube';
// Use actual hostname for IMAP/SMTP to match SSL certificate
\$config['imap_host'] = 'ssl://$HOSTNAME:993';
\$config['smtp_host'] = 'tls://$HOSTNAME:587';
// Alternatively, for localhost connections without SSL cert issues:
// \$config['imap_host'] = 'localhost:143';
// \$config['smtp_host'] = 'localhost:587';
\$config['des_key'] = '$DES_KEY';
\$config['plugins'] = array('archive', 'zipdownload');
?>
EOF
    fi

    mark_checkpoint "roundcube_install"
fi

# ------------------------------------------------------------------------------
# 8b. NGINX VIRTUAL SERVERS
# ------------------------------------------------------------------------------
if ! skip_if_done "nginx_vhosts"; then
    echo -e "${YELLOW}>> Configuring Nginx virtual servers...${NC}"
    
    # Detect PHP-FPM socket path
    PHP_FPM_SOCK=$(find /var/run/php -name "php*-fpm.sock" 2>/dev/null | head -1)
    if [ -z "$PHP_FPM_SOCK" ]; then
        PHP_FPM_SOCK="/var/run/php/php-fpm.sock"
    fi

    # Roundcube virtual server (mailbox hostname)
    cat > /etc/nginx/sites-available/roundcube <<EOF
server {
    listen 80;
    server_name $MAILBOX_FQDN;
    return 301 https://\$server_name\$request_uri;
}

server {
    listen 443 ssl http2;
    server_name $MAILBOX_FQDN;

    ssl_certificate /etc/letsencrypt/live/$MAILBOX_FQDN/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$MAILBOX_FQDN/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers HIGH:!aNULL:!MD5;

    root /var/www/mail;
    index index.php index.html;

    location / {
        try_files \$uri \$uri/ /index.php?\$args;
    }

    location ~ \.php\$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:$PHP_FPM_SOCK;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        include fastcgi_params;
    }

    location ~ /\. {
        deny all;
    }

    location ~* ^/(config|temp|logs)/ {
        deny all;
    }
}
EOF

    # PostfixAdmin virtual server (hostname/secret_path)
    cat > /etc/nginx/sites-available/postfixadmin <<EOF
server {
    listen 80;
    server_name $HOSTNAME;
    return 301 https://\$server_name\$request_uri;
}

server {
    listen 443 ssl http2;
    server_name $HOSTNAME;

    ssl_certificate /etc/letsencrypt/live/$HOSTNAME/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$HOSTNAME/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers HIGH:!aNULL:!MD5;

    # Root redirects to mailbox
    location = / {
        return 301 https://$MAILBOX_FQDN;
    }

    # PostfixAdmin served at secret path
    location /$POSTFIXADMIN_PATH {
        alias /var/www/postfixadmin;
        index index.php index.html;

        if (!-e \$request_filename) {
            rewrite ^/$POSTFIXADMIN_PATH/(.+)\$ /$POSTFIXADMIN_PATH/index.php?\$1 last;
        }

        location ~ \.php\$ {
            if (!-f \$request_filename) { return 404; }
            include snippets/fastcgi-php.conf;
            fastcgi_pass unix:$PHP_FPM_SOCK;
            fastcgi_param SCRIPT_FILENAME \$request_filename;
            include fastcgi_params;
        }
    }

    location ~ /\. {
        deny all;
    }
}
EOF

    # Enable sites
    ln -sf /etc/nginx/sites-available/roundcube /etc/nginx/sites-enabled/
    ln -sf /etc/nginx/sites-available/postfixadmin /etc/nginx/sites-enabled/
    
    # Remove default site if exists
    rm -f /etc/nginx/sites-enabled/default

    # Test nginx configuration
    nginx -t

    mark_checkpoint "nginx_vhosts"
fi

# ------------------------------------------------------------------------------
# 9. FINALIZATION
# ------------------------------------------------------------------------------
if ! skip_if_done "rspamd_install"; then
    echo -e "${YELLOW}>> Installing Rspamd...${NC}"
    apt-get install -y rspamd

    mark_checkpoint "rspamd_install"
fi

if ! skip_if_done "sieve_setup"; then
    echo -e "${YELLOW}>> Setting up Sieve Rules (Dovecot 2.4)...${NC}"
    
    # Global Sieve for Spam moving
    mkdir -p /etc/dovecot/sieve
    cat > /etc/dovecot/sieve/move-spam.sieve <<EOF
require ["fileinto"];
if header :is "X-Spam" "Yes" {
  fileinto "Junk";
}
EOF
    sievec /etc/dovecot/sieve/move-spam.sieve
    
    # Dovecot 2.4 configuration - uses sieve_script blocks instead of sieve_before
    # See: https://doc.dovecot.org/2.4.0/settings/plugin/sieve-plugin.html
    cat > /etc/dovecot/conf.d/90-sieve.conf <<EOF
# Sieve configuration for Dovecot 2.4+
# Script storages are configured using sieve_script blocks

# Global spam filter script (runs before user scripts)
sieve_script spam_filter {
  sieve_script_type = before
  path = /etc/dovecot/sieve/move-spam.sieve
}
EOF

    # Enable sieve plugin in LMTP using Dovecot 2.4 syntax
    cat > /etc/dovecot/conf.d/20-lmtp-local.conf <<EOF
# LMTP configuration with Sieve (Dovecot 2.4)
protocol lmtp {
  mail_plugins {
    sieve = yes
  }
}
EOF

    mark_checkpoint "sieve_setup"
fi

if ! skip_if_done "services_restart"; then
    echo -e "${YELLOW}>> Restarting all services...${NC}"
    
    # Restart All
    systemctl restart postfix dovecot rspamd nginx

    mark_checkpoint "services_restart"
fi

echo -e "${GREEN}================================================================${NC}"
echo -e "${GREEN} DEPLOYMENT COMPLETE (PostgreSQL Version 3) ${NC}"
echo -e "${GREEN}================================================================${NC}"
echo -e ""
echo -e "${CYAN}URLS:${NC}"
echo -e "  PostfixAdmin:    https://$HOSTNAME/$POSTFIXADMIN_PATH"
echo -e "  Webmail:         https://$MAILBOX_FQDN"
echo -e ""
echo -e "${CYAN}CREDENTIALS:${NC}"
echo -e "  PostfixAdmin Setup Password: $POSTFIXADMIN_SETUP_PASSWORD"
echo -e "  DB Root User:                postgres"
echo -e "  DB Root Password:            $DB_ROOT_PASS"
echo -e "  DB Postfix User:             $DB_POSTFIX_USER"
echo -e "  DB Postfix Password:         $DB_POSTFIX_PASS"
echo -e "  DB Roundcube User:           $DB_ROUNDCUBE_USER"
echo -e "  DB Roundcube Password:       $DB_ROUNDCUBE_PASS"
echo -e ""
echo -e "${CYAN}CONFIGURATION:${NC}"
echo -e "  Mailgun Login:    $MAILGUN_LOGIN"
echo -e "  Mailgun Domain:   $MAILGUN_DOMAIN"
echo -e "  Hostname:         $HOSTNAME"
echo -e "  Mailbox FQDN:     $MAILBOX_FQDN"
echo -e ""
echo -e "${YELLOW}Note: DNS A records must exist for both hostnames before running this script:${NC}"
echo -e "  - $HOSTNAME"
echo -e "  - $MAILBOX_FQDN"
echo ""
echo -e "${YELLOW}SSL certificates have been automatically obtained via Let's Encrypt.${NC}"
echo ""
echo -e "${YELLOW}To reset and start fresh, run:${NC}"
echo -e "  rm -rf /var/lib/mail-setup"
