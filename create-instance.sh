#!/bin/bash

# ==============================================================================
# GCP MAIL SERVER INSTANCE CREATOR
# Creates a Compute Engine instance configured for mail server deployment
# ==============================================================================

set -e

# ------------------------------------------------------------------------------
# VISUAL FEEDBACK COLORS
# ------------------------------------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# ------------------------------------------------------------------------------
# HELPER FUNCTIONS
# ------------------------------------------------------------------------------
print_header() {
    echo -e "\n${BLUE}══════════════════════════════════════════════════════════════════${NC}"
    echo -e "${BLUE}  $1${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════════════${NC}\n"
}

print_step() {
    echo -e "${CYAN}>> $1${NC}"
}

print_success() {
    echo -e "${GREEN}✓ $1${NC}"
}

print_warning() {
    echo -e "${YELLOW}⚠ $1${NC}"
}

print_error() {
    echo -e "${RED}✗ $1${NC}"
}

cleanup_on_error() {
    local exit_code=$?
    if [ $exit_code -ne 0 ]; then
        print_error "An error occurred. Cleaning up..."
        
        # Attempt to delete resources created during this run
        if [ -n "$STATIC_IP_CREATED" ] && [ "$STATIC_IP_CREATED" = "true" ]; then
            print_warning "Attempting to release static IP: $STATIC_IP_NAME"
            gcloud compute addresses delete "$STATIC_IP_NAME" --region="$REGION" --quiet 2>/dev/null || true
        fi
        
        if [ -n "$INSTANCE_CREATED" ] && [ "$INSTANCE_CREATED" = "true" ]; then
            print_warning "Attempting to delete instance: $HOSTNAME"
            gcloud compute instances delete "$HOSTNAME" --zone="$ZONE" --quiet 2>/dev/null || true
        fi
    fi
    exit $exit_code
}

trap cleanup_on_error EXIT

# ------------------------------------------------------------------------------
# UTILITY FUNCTIONS
# ------------------------------------------------------------------------------
generate_password() {
    # Generate a secure random password (32 characters, alphanumeric + special)
    openssl rand -base64 32 | tr -d '/+=' | head -c 32
}

# ------------------------------------------------------------------------------
# USAGE AND ARGUMENT PARSING
# ------------------------------------------------------------------------------
usage() {
    cat << EOF
Usage: $0 -h <hostname> -d <domain> [-z <zone-name>] [--skip-setup]

Creates a GCP Compute Engine instance configured for mail server deployment.

Required Arguments:
    -h, --hostname      Hostname for the instance (e.g., mail)
    -d, --domain        Main domain name (e.g., example.com)

Optional Arguments:
    -m, --mailbox       Mailbox subdomain (default: webmail)
    -z, --zone-name     DNS zone name (default: domain with dots replaced by dashes)
    --skip-setup        Skip automatic mail server setup (only create instance)
    --help              Show this help message

Example:
    $0 -h mail -d example.com
    $0 -h mail -d example.com -m webmail
    $0 -h mail -d example.com -z my-custom-zone
    $0 -h mail -d example.com --skip-setup

Instance Specifications:
    - Machine Type: e2-micro
    - OS: Debian 13 (Trixie) x86-64
    - Boot Disk: 30GB Standard Persistent Disk
    - Network Tags: http-server, https-server, mail-server
    - Region: us-central1 (zone selected automatically)
    - Ops Agent: Enabled
    - Service Account: Default

DNS Configuration:
    - Creates A record for <hostname>.<domain>
    - Creates A record for <mailbox>.<domain>
    - Creates MX record for <hostname>.<domain>
    - Static IP named: static-ip-<hostname>

Mail Server Setup:
    After instance creation, the script will automatically:
    - Upload and run $SETUP_SCRIPT on the instance
    - Configure Postfix, Dovecot, PostgreSQL, Nginx
    - Set up SSL certificates via Let's Encrypt
    - Install Roundcube webmail and PostfixAdmin

EOF
    exit 0
}

# Parse arguments
HOSTNAME=""
DOMAIN=""
MAILBOX_SUBDOMAIN="webmail"
DNS_ZONE_NAME=""
SKIP_SETUP="false"
SETUP_SCRIPT="setup-debian-13-trixie.sh"

while [[ $# -gt 0 ]]; do
    case $1 in
        -h|--hostname)
            HOSTNAME="$2"
            shift 2
            ;;
        -d|--domain)
            DOMAIN="$2"
            shift 2
            ;;
        -m|--mailbox)
            MAILBOX_SUBDOMAIN="$2"
            shift 2
            ;;
        -z|--zone-name)
            DNS_ZONE_NAME="$2"
            shift 2
            ;;
        --skip-setup)
            SKIP_SETUP="true"
            shift
            ;;
        --help)
            usage
            ;;
        *)
            print_error "Unknown option: $1"
            usage
            ;;
    esac
done

# Validate required arguments
if [ -z "$HOSTNAME" ]; then
    print_error "Hostname is required (-h or --hostname)"
    usage
fi

if [ -z "$DOMAIN" ]; then
    print_error "Domain is required (-d or --domain)"
    usage
fi

# Set default DNS zone name if not provided
if [ -z "$DNS_ZONE_NAME" ]; then
    DNS_ZONE_NAME=$(echo "$DOMAIN" | tr '.' '-')
fi

# Derived variables
FQDN="${HOSTNAME}.${DOMAIN}"
MAILBOX_FQDN="${MAILBOX_SUBDOMAIN}.${DOMAIN}"
STATIC_IP_NAME="static-ip-${HOSTNAME}"
REGION="us-central1"
MACHINE_TYPE="e2-micro"
BOOT_DISK_SIZE="30GB"
BOOT_DISK_TYPE="pd-standard"
IMAGE_FAMILY="debian-13"
IMAGE_PROJECT="debian-cloud"
NETWORK_TAGS="http-server,https-server,mail-server"

# Tracking variables for cleanup
STATIC_IP_CREATED="false"
INSTANCE_CREATED="false"

# ------------------------------------------------------------------------------
# MAIN SCRIPT
# ------------------------------------------------------------------------------
print_header "GCP Mail Server Instance Creator"

echo -e "Configuration:"
echo -e "  Hostname:        ${CYAN}$HOSTNAME${NC}"
echo -e "  Domain:          ${CYAN}$DOMAIN${NC}"
echo -e "  FQDN:            ${CYAN}$FQDN${NC}"
echo -e "  Mailbox FQDN:    ${CYAN}$MAILBOX_FQDN${NC}"
echo -e "  DNS Zone:        ${CYAN}$DNS_ZONE_NAME${NC}"
echo -e "  Static IP Name:  ${CYAN}$STATIC_IP_NAME${NC}"
echo -e "  Region:          ${CYAN}$REGION${NC}"
echo -e "  Machine Type:    ${CYAN}$MACHINE_TYPE${NC}"
echo -e "  Boot Disk:       ${CYAN}$BOOT_DISK_SIZE $BOOT_DISK_TYPE${NC}"
echo -e "  OS:              ${CYAN}Debian 13 (Trixie) x86-64${NC}"
echo -e "  Network Tags:    ${CYAN}$NETWORK_TAGS${NC}"
echo ""

# ------------------------------------------------------------------------------
# STEP 1: CHECK GCLOUD CLI
# ------------------------------------------------------------------------------
print_header "Step 1: Checking Google Cloud CLI"

if ! command -v gcloud &> /dev/null; then
    print_error "gcloud CLI is not installed. Please install it first:"
    echo "  https://cloud.google.com/sdk/docs/install"
    exit 1
fi

print_success "gcloud CLI is installed"

# ------------------------------------------------------------------------------
# STEP 2: AUTHENTICATE
# ------------------------------------------------------------------------------
print_header "Step 2: Authentication"

print_step "Checking current authentication status..."

# Check if already authenticated
CURRENT_ACCOUNT=$(gcloud auth list --filter=status:ACTIVE --format="value(account)" 2>/dev/null || true)

if [ -n "$CURRENT_ACCOUNT" ]; then
    print_success "Already authenticated as: $CURRENT_ACCOUNT"
    echo ""
    read -p "Do you want to use this account? (Y/n): " USE_CURRENT
    if [[ "$USE_CURRENT" =~ ^[Nn] ]]; then
        print_step "Initiating new authentication..."
        gcloud auth login --no-launch-browser
        CURRENT_ACCOUNT=$(gcloud auth list --filter=status:ACTIVE --format="value(account)")
    fi
else
    print_step "No active authentication found. Initiating login..."
    gcloud auth login --no-launch-browser
    CURRENT_ACCOUNT=$(gcloud auth list --filter=status:ACTIVE --format="value(account)")
fi

print_success "Authenticated as: $CURRENT_ACCOUNT"

# ------------------------------------------------------------------------------
# STEP 3: SELECT PROJECT
# ------------------------------------------------------------------------------
print_header "Step 3: Project Selection"

print_step "Fetching available projects..."

# Get list of projects
PROJECTS=$(gcloud projects list --format="table(projectId,name)" 2>/dev/null)

if [ -z "$PROJECTS" ]; then
    print_error "No projects found or unable to list projects."
    exit 1
fi

echo ""
echo "Available Projects:"
echo "$PROJECTS"
echo ""

# Get current project if set
CURRENT_PROJECT=$(gcloud config get-value project 2>/dev/null || true)

if [ -n "$CURRENT_PROJECT" ]; then
    echo -e "Current project: ${CYAN}$CURRENT_PROJECT${NC}"
    read -p "Use this project? (Y/n): " USE_CURRENT_PROJECT
    if [[ "$USE_CURRENT_PROJECT" =~ ^[Nn] ]]; then
        CURRENT_PROJECT=""
    fi
fi

if [ -z "$CURRENT_PROJECT" ]; then
    read -p "Enter the Project ID to use: " SELECTED_PROJECT
    
    # Validate project exists
    if ! gcloud projects describe "$SELECTED_PROJECT" &>/dev/null; then
        print_error "Project '$SELECTED_PROJECT' not found or you don't have access."
        exit 1
    fi
    
    gcloud config set project "$SELECTED_PROJECT"
    CURRENT_PROJECT="$SELECTED_PROJECT"
fi

print_success "Using project: $CURRENT_PROJECT"

# ------------------------------------------------------------------------------
# STEP 4: VERIFY DNS ZONE
# ------------------------------------------------------------------------------
print_header "Step 4: Verifying DNS Zone"

print_step "Checking if DNS zone '$DNS_ZONE_NAME' exists..."

# Check if the DNS zone exists
DNS_ZONE_INFO=$(gcloud dns managed-zones describe "$DNS_ZONE_NAME" --format="value(dnsName)" 2>/dev/null || true)

if [ -z "$DNS_ZONE_INFO" ]; then
    print_error "DNS zone '$DNS_ZONE_NAME' does not exist in project '$CURRENT_PROJECT'."
    echo ""
    echo "Please create the DNS zone first using:"
    echo "  gcloud dns managed-zones create $DNS_ZONE_NAME --dns-name=\"$DOMAIN.\" --description=\"DNS zone for $DOMAIN\""
    echo ""
    echo "Or specify a different zone name using the -z option."
    exit 1
fi

# Verify the DNS zone matches the domain
EXPECTED_DNS_NAME="${DOMAIN}."
if [ "$DNS_ZONE_INFO" != "$EXPECTED_DNS_NAME" ]; then
    print_warning "DNS zone '$DNS_ZONE_NAME' has DNS name '$DNS_ZONE_INFO' but expected '$EXPECTED_DNS_NAME'"
    read -p "Continue anyway? (y/N): " CONTINUE_ANYWAY
    if [[ ! "$CONTINUE_ANYWAY" =~ ^[Yy] ]]; then
        exit 1
    fi
fi

print_success "DNS zone '$DNS_ZONE_NAME' exists with DNS name: $DNS_ZONE_INFO"

# ------------------------------------------------------------------------------
# STEP 5: MAIL SERVER CONFIGURATION (if not skipping setup)
# ------------------------------------------------------------------------------
if [ "$SKIP_SETUP" != "true" ]; then
    print_header "Step 5: Mail Server Configuration"
    
    print_step "Collecting Mailgun SMTP credentials..."
    echo ""
    
    read -p "Mailgun SMTP Login (e.g., postmaster@mg.$DOMAIN): " MAILGUN_LOGIN
    read -s -p "Mailgun SMTP Password: " MAILGUN_PASSWORD
    echo ""
    read -p "Mailgun SMTP Domain (smtp.mailgun.org for US, smtp.eu.mailgun.org for EU) [smtp.mailgun.org]: " MAILGUN_DOMAIN
    MAILGUN_DOMAIN=${MAILGUN_DOMAIN:-smtp.mailgun.org}
    
    print_success "Mailgun credentials collected"
    
    print_step "Generating secure database passwords..."
    DB_ROOT_PASS=$(generate_password)
    DB_POSTFIX_PASS=$(generate_password)
    DB_ROUNDCUBE_PASS=$(generate_password)
    
    print_success "Database passwords generated"
    echo ""
    echo -e "${YELLOW}Note: Database passwords have been auto-generated and will be displayed at the end.${NC}"
fi

# ------------------------------------------------------------------------------
# STEP 6: SELECT ZONE
# ------------------------------------------------------------------------------
print_header "Step 6: Selecting Compute Zone"

print_step "Fetching available zones in $REGION..."

# Get available zones in the region
AVAILABLE_ZONES=$(gcloud compute zones list --filter="region:($REGION)" --format="value(name)" 2>/dev/null)

if [ -z "$AVAILABLE_ZONES" ]; then
    print_error "No zones available in region $REGION"
    exit 1
fi

echo "Available zones in $REGION:"
echo "$AVAILABLE_ZONES" | nl -w2 -s'. '
echo ""

# Select first available zone by default
ZONE=$(echo "$AVAILABLE_ZONES" | head -1)

read -p "Enter zone number or name (default: $ZONE): " ZONE_INPUT

if [ -n "$ZONE_INPUT" ]; then
    # Check if input is a number
    if [[ "$ZONE_INPUT" =~ ^[0-9]+$ ]]; then
        ZONE=$(echo "$AVAILABLE_ZONES" | sed -n "${ZONE_INPUT}p")
    else
        ZONE="$ZONE_INPUT"
    fi
fi

# Validate zone
if ! echo "$AVAILABLE_ZONES" | grep -qx "$ZONE"; then
    print_error "Invalid zone: $ZONE"
    exit 1
fi

print_success "Selected zone: $ZONE"

# ------------------------------------------------------------------------------
# STEP 7: CREATE STATIC IP
# ------------------------------------------------------------------------------
print_header "Step 7: Creating Static IP Address"

print_step "Checking if static IP '$STATIC_IP_NAME' already exists..."

EXISTING_IP=$(gcloud compute addresses describe "$STATIC_IP_NAME" --region="$REGION" --format="value(address)" 2>/dev/null || true)

if [ -n "$EXISTING_IP" ]; then
    print_warning "Static IP '$STATIC_IP_NAME' already exists with address: $EXISTING_IP"
    read -p "Use existing IP? (Y/n): " USE_EXISTING_IP
    if [[ "$USE_EXISTING_IP" =~ ^[Nn] ]]; then
        print_error "Cannot proceed without a static IP. Please choose a different hostname or delete the existing IP."
        exit 1
    fi
    STATIC_IP="$EXISTING_IP"
else
    print_step "Creating static IP address '$STATIC_IP_NAME'..."
    gcloud compute addresses create "$STATIC_IP_NAME" \
        --region="$REGION" \
        --network-tier=PREMIUM
    
    STATIC_IP_CREATED="true"
    STATIC_IP=$(gcloud compute addresses describe "$STATIC_IP_NAME" --region="$REGION" --format="value(address)")
fi

print_success "Static IP address: $STATIC_IP"

# ------------------------------------------------------------------------------
# STEP 8: CREATE INSTANCE
# ------------------------------------------------------------------------------
print_header "Step 8: Creating Compute Instance"

print_step "Checking if instance '$HOSTNAME' already exists..."

EXISTING_INSTANCE=$(gcloud compute instances describe "$HOSTNAME" --zone="$ZONE" --format="value(name)" 2>/dev/null || true)

if [ -n "$EXISTING_INSTANCE" ]; then
    print_error "Instance '$HOSTNAME' already exists in zone '$ZONE'."
    echo "Please choose a different hostname or delete the existing instance."
    exit 1
fi

print_step "Creating instance '$HOSTNAME'..."

# Create the instance with all specifications
gcloud compute instances create "$HOSTNAME" \
    --zone="$ZONE" \
    --machine-type="$MACHINE_TYPE" \
    --image-family="$IMAGE_FAMILY" \
    --image-project="$IMAGE_PROJECT" \
    --boot-disk-size="$BOOT_DISK_SIZE" \
    --boot-disk-type="$BOOT_DISK_TYPE" \
    --address="$STATIC_IP" \
    --tags="$NETWORK_TAGS" \
    --hostname="$FQDN" \
    --metadata=enable-osconfig=TRUE,enable-guest-attributes=TRUE \
    --scopes=default \
    --no-shielded-secure-boot \
    --shielded-vtpm \
    --shielded-integrity-monitoring \
    --labels=goog-ops-agent-policy=v2-x86-64-zone-default \
    --public-ptr \
    --public-ptr-domain="$FQDN"

INSTANCE_CREATED="true"

print_success "Instance '$HOSTNAME' created successfully"

# ------------------------------------------------------------------------------
# STEP 9: CONFIGURE DNS RECORDS
# ------------------------------------------------------------------------------
print_header "Step 9: Configuring DNS Records"

print_step "Creating DNS A record for $FQDN..."

# Clean up any stale transaction file
if [ -f "transaction.yaml" ]; then
    print_warning "Removing stale transaction.yaml"
    rm -f transaction.yaml
fi

# Abort any pending transaction on the server (ignore error if none exists)
gcloud dns record-sets transaction abort --zone="$DNS_ZONE_NAME" 2>/dev/null || true

# Start a DNS transaction
if ! gcloud dns record-sets transaction start --zone="$DNS_ZONE_NAME"; then
    print_error "Failed to start DNS transaction. Trying direct creation..."
    
    # Fallback to direct creation if transaction fails
    gcloud dns record-sets create "${FQDN}." --zone="$DNS_ZONE_NAME" --type=A --ttl=300 --rrdatas="$STATIC_IP" || \
    gcloud dns record-sets update "${FQDN}." --zone="$DNS_ZONE_NAME" --type=A --ttl=300 --rrdatas="$STATIC_IP"
else
    # Check if record already exists and remove it
    EXISTING_RECORD=$(gcloud dns record-sets list --zone="$DNS_ZONE_NAME" --name="${FQDN}." --type=A --format="value(rrdatas)" 2>/dev/null || true)
    if [ -n "$EXISTING_RECORD" ]; then
        print_warning "Removing existing A record for $FQDN"
        gcloud dns record-sets transaction remove --zone="$DNS_ZONE_NAME" --name="${FQDN}." --type=A --ttl=300 "$EXISTING_RECORD"
    fi

    # Add the new record
    gcloud dns record-sets transaction add --zone="$DNS_ZONE_NAME" --name="${FQDN}." --type=A --ttl=300 "$STATIC_IP"

    # Execute the transaction
    if ! gcloud dns record-sets transaction execute --zone="$DNS_ZONE_NAME"; then
        print_error "DNS transaction failed. Attempting direct creation..."
        rm -f transaction.yaml
        gcloud dns record-sets create "${FQDN}." --zone="$DNS_ZONE_NAME" --type=A --ttl=300 --rrdatas="$STATIC_IP" || \
        gcloud dns record-sets update "${FQDN}." --zone="$DNS_ZONE_NAME" --type=A --ttl=300 --rrdatas="$STATIC_IP"
    fi
fi

print_success "DNS A record configured for $FQDN -> $STATIC_IP"

print_step "Creating DNS A record for $MAILBOX_FQDN..."

# Clean up transaction file for next step
rm -f transaction.yaml

# Start a new transaction for mailbox record
if ! gcloud dns record-sets transaction start --zone="$DNS_ZONE_NAME"; then
    print_error "Failed to start DNS transaction for mailbox. Trying direct creation..."
    
    gcloud dns record-sets create "${MAILBOX_FQDN}." --zone="$DNS_ZONE_NAME" --type=A --ttl=300 --rrdatas="$STATIC_IP" || \
    gcloud dns record-sets update "${MAILBOX_FQDN}." --zone="$DNS_ZONE_NAME" --type=A --ttl=300 --rrdatas="$STATIC_IP"
else
    # Check if mailbox record already exists and remove it
    EXISTING_MAILBOX_RECORD=$(gcloud dns record-sets list --zone="$DNS_ZONE_NAME" --name="${MAILBOX_FQDN}." --type=A --format="value(rrdatas)" 2>/dev/null || true)
    if [ -n "$EXISTING_MAILBOX_RECORD" ]; then
        print_warning "Removing existing A record for $MAILBOX_FQDN"
        gcloud dns record-sets transaction remove --zone="$DNS_ZONE_NAME" --name="${MAILBOX_FQDN}." --type=A --ttl=300 "$EXISTING_MAILBOX_RECORD"
    fi

    # Add the mailbox record
    gcloud dns record-sets transaction add --zone="$DNS_ZONE_NAME" --name="${MAILBOX_FQDN}." --type=A --ttl=300 "$STATIC_IP"

    # Execute the transaction
    if ! gcloud dns record-sets transaction execute --zone="$DNS_ZONE_NAME"; then
        print_error "DNS transaction failed for mailbox. Attempting direct creation..."
        rm -f transaction.yaml
        gcloud dns record-sets create "${MAILBOX_FQDN}." --zone="$DNS_ZONE_NAME" --type=A --ttl=300 --rrdatas="$STATIC_IP" || \
        gcloud dns record-sets update "${MAILBOX_FQDN}." --zone="$DNS_ZONE_NAME" --type=A --ttl=300 --rrdatas="$STATIC_IP"
    fi
fi

print_success "DNS A record configured for $MAILBOX_FQDN -> $STATIC_IP"

print_step "Creating DNS MX record for $DOMAIN..."

# Clean up transaction file
rm -f transaction.yaml

# Start a new transaction for MX record
if ! gcloud dns record-sets transaction start --zone="$DNS_ZONE_NAME"; then
    print_error "Failed to start DNS transaction for MX. Trying direct creation..."
    
    gcloud dns record-sets create "${DOMAIN}." --zone="$DNS_ZONE_NAME" --type=MX --ttl=300 --rrdatas="10 ${FQDN}." || \
    gcloud dns record-sets update "${DOMAIN}." --zone="$DNS_ZONE_NAME" --type=MX --ttl=300 --rrdatas="10 ${FQDN}."
else
    # Check if MX record already exists and remove it
    EXISTING_MX_RECORD=$(gcloud dns record-sets list --zone="$DNS_ZONE_NAME" --name="${DOMAIN}." --type=MX --format="value(rrdatas)" 2>/dev/null || true)
    if [ -n "$EXISTING_MX_RECORD" ]; then
        print_warning "Removing existing MX record for $DOMAIN"
        gcloud dns record-sets transaction remove --zone="$DNS_ZONE_NAME" --name="${DOMAIN}." --type=MX --ttl=300 "$EXISTING_MX_RECORD"
    fi

    # Add the MX record
    gcloud dns record-sets transaction add --zone="$DNS_ZONE_NAME" --name="${DOMAIN}." --type=MX --ttl=300 "10 ${FQDN}."

    # Execute the transaction
    if ! gcloud dns record-sets transaction execute --zone="$DNS_ZONE_NAME"; then
        print_error "DNS transaction failed for MX. Attempting direct creation..."
        rm -f transaction.yaml
        gcloud dns record-sets create "${DOMAIN}." --zone="$DNS_ZONE_NAME" --type=MX --ttl=300 --rrdatas="10 ${FQDN}." || \
        gcloud dns record-sets update "${DOMAIN}." --zone="$DNS_ZONE_NAME" --type=MX --ttl=300 --rrdatas="10 ${FQDN}."
    fi
fi

print_success "DNS MX record configured for $DOMAIN -> 10 $FQDN"

# ------------------------------------------------------------------------------
# STEP 10: RUN MAIL SERVER SETUP (if not skipping)
# ------------------------------------------------------------------------------
SETUP_SUCCESS="false"
if [ "$SKIP_SETUP" != "true" ]; then
    print_header "Step 10: Running Mail Server Setup"
    
    print_step "Waiting for instance to be ready..."
    sleep 30
    
    # Wait for SSH to be available
    print_step "Waiting for SSH to become available..."
    MAX_RETRIES=30
    RETRY_COUNT=0
    while [ $RETRY_COUNT -lt $MAX_RETRIES ]; do
        if gcloud compute ssh "$HOSTNAME" --zone="$ZONE" --command="echo 'SSH ready'" 2>/dev/null; then
            print_success "SSH connection established"
            break
        fi
        RETRY_COUNT=$((RETRY_COUNT + 1))
        echo -e "  Attempt $RETRY_COUNT/$MAX_RETRIES - waiting 10 seconds..."
        sleep 10
    done
    
    if [ $RETRY_COUNT -eq $MAX_RETRIES ]; then
        print_error "Could not establish SSH connection after $MAX_RETRIES attempts"
        print_warning "You can manually run $SETUP_SCRIPT later using:"
        echo -e "  ${CYAN}gcloud compute ssh $HOSTNAME --zone=$ZONE${NC}"
        echo -e "  ${CYAN}sudo bash $SETUP_SCRIPT${NC}"
    else
        # Get the directory where this script is located
        SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        
        print_step "Uploading $SETUP_SCRIPT to instance..."
        gcloud compute scp "$SCRIPT_DIR/$SETUP_SCRIPT" "$HOSTNAME:/tmp/$SETUP_SCRIPT" --zone="$ZONE"
        
        print_success "$SETUP_SCRIPT uploaded to instance"
        
        print_step "Running mail server setup on instance..."
        echo -e "${YELLOW}This may take 15-30 minutes. Please wait...${NC}"
        echo ""
        
        # Run $SETUP_SCRIPT with all parameters
        gcloud compute ssh "$HOSTNAME" --zone="$ZONE" --command="sudo bash /tmp/$SETUP_SCRIPT \
            --domain '$DOMAIN' \
            --hostname '$FQDN' \
            --mailbox-subdomain '$MAILBOX_SUBDOMAIN' \
            --mailgun-login '$MAILGUN_LOGIN' \
            --mailgun-pass '$MAILGUN_PASSWORD' \
            --mailgun-domain '$MAILGUN_DOMAIN' \
            --db-root-pass '$DB_ROOT_PASS' \
            --db-postfix-pass '$DB_POSTFIX_PASS' \
            --db-roundcube-pass '$DB_ROUNDCUBE_PASS'"
        
        if [ $? -eq 0 ]; then
            SETUP_SUCCESS="true"
            print_success "Mail server setup completed successfully!"
        else
            print_error "Mail server setup encountered errors"
            print_warning "You can SSH into the instance and check logs or re-run $SETUP_SCRIPT"
        fi
    fi
fi

# ------------------------------------------------------------------------------
# SUMMARY
# ------------------------------------------------------------------------------
print_header "Deployment Summary"

echo -e "${GREEN}═══════════════════════════════════════════════════════════════════${NC}"
if [ "$SETUP_SUCCESS" = "true" ]; then
    echo -e "${GREEN}              MAIL SERVER DEPLOYED SUCCESSFULLY                    ${NC}"
else
    echo -e "${GREEN}                    INSTANCE CREATED SUCCESSFULLY                   ${NC}"
fi
echo -e "${GREEN}═══════════════════════════════════════════════════════════════════${NC}"
echo ""
echo -e "  ${CYAN}Instance Details:${NC}"
echo -e "    Name:              $HOSTNAME"
echo -e "    FQDN:              $FQDN"
echo -e "    Mailbox FQDN:      $MAILBOX_FQDN"
echo -e "    Zone:              $ZONE"
echo -e "    Machine Type:      $MACHINE_TYPE"
echo -e "    OS:                Debian 13 (Trixie) x86-64"
echo -e "    Boot Disk:         $BOOT_DISK_SIZE $BOOT_DISK_TYPE"
echo ""
echo -e "  ${CYAN}Network Configuration:${NC}"
echo -e "    Static IP:         $STATIC_IP"
echo -e "    Static IP Name:    $STATIC_IP_NAME"
echo -e "    Network Tags:      $NETWORK_TAGS"
echo ""
echo -e "  ${CYAN}DNS Configuration:${NC}"
echo -e "    DNS Zone:          $DNS_ZONE_NAME"
echo -e "    A Record:          $FQDN -> $STATIC_IP"
echo -e "    A Record:          $ADMIN_FQDN -> $STATIC_IP"
echo ""
echo -e "  ${CYAN}Project:${NC}"
echo -e "    Project ID:        $CURRENT_PROJECT"
echo -e "    Account:           $CURRENT_ACCOUNT"
echo ""
echo -e "  ${CYAN}Additional Info:${NC}"
echo -e "    Ops Agent:         Installation initiated"
echo -e "    Service Account:   Default"
echo -e "    Backup Policy:     None"

if [ "$SKIP_SETUP" != "true" ]; then
    echo ""
    echo -e "  ${CYAN}Database Credentials (SAVE THESE):${NC}"
    echo -e "    PostgreSQL Root:   $DB_ROOT_PASS"
    echo -e "    Postfix DB User:   $DB_POSTFIX_PASS"
    echo -e "    Roundcube DB User: $DB_ROUNDCUBE_PASS"
fi

echo ""
echo -e "${GREEN}═══════════════════════════════════════════════════════════════════${NC}"
echo ""

if [ "$SETUP_SUCCESS" = "true" ]; then
    echo -e "${CYAN}Access Points:${NC}"
    echo -e "  Webmail:        https://$FQDN"
    echo -e "  PostfixAdmin:   https://$ADMIN_FQDN/setup.php"
    echo ""
    echo -e "${YELLOW}Next Steps:${NC}"
    echo -e "  1. Complete PostfixAdmin setup at https://$ADMIN_FQDN/setup.php"
    echo -e "  2. Configure reverse DNS (PTR record) for $STATIC_IP"
    echo -e "     This requires setting up PTR record in GCP Console or via support."
    echo ""
elif [ "$SKIP_SETUP" = "true" ]; then
    echo -e "${YELLOW}Next Steps:${NC}"
    echo -e "  1. SSH into the instance:"
    echo -e "     ${CYAN}gcloud compute ssh $HOSTNAME --zone=$ZONE${NC}"
    echo ""
    echo -e "  2. Run the mail server setup script:"
    echo -e "     ${CYAN}sudo bash $SETUP_SCRIPT${NC}"
    echo ""
    echo -e "  3. Configure reverse DNS (PTR record) for $STATIC_IP"
    echo -e "     This requires setting up PTR record in GCP Console or via support."
    echo ""
else
    echo -e "${YELLOW}Next Steps:${NC}"
    echo -e "  1. SSH into the instance to troubleshoot or re-run setup:"
    echo -e "     ${CYAN}gcloud compute ssh $HOSTNAME --zone=$ZONE${NC}"
    echo ""
    echo -e "  2. Re-run the mail server setup script if needed:"
    echo -e "     ${CYAN}sudo bash /tmp/$SETUP_SCRIPT${NC}"
    echo ""
    echo -e "  3. Configure reverse DNS (PTR record) for $STATIC_IP"
    echo -e "     This requires setting up PTR record in GCP Console or via support."
    echo ""
fi

# Reset trap
trap - EXIT

print_success "Script completed successfully!"
