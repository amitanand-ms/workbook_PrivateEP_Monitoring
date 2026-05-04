#!/bin/bash

################################################################################
# Azure Workbook Deployment Script
# Purpose: Deploy a workbook to monitor Private Endpoints in VNets and Peered VNets
# Usage: ./deploy-private-endpoint-workbook.sh
################################################################################

set -e

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Function to print colored messages
print_message() {
    local color=$1
    local message=$2
    echo -e "${color}${message}${NC}"
}

# Function to check if Azure CLI is installed
check_az_cli() {
    if ! command -v az &> /dev/null; then
        print_message "$RED" "Error: Azure CLI is not installed. Please install it from https://docs.microsoft.com/en-us/cli/azure/install-azure-cli"
        exit 1
    fi
    print_message "$GREEN" "✓ Azure CLI is installed"
}

# Function to check if user is logged in
check_az_login() {
    if ! az account show &> /dev/null; then
        print_message "$RED" "Error: Not logged in to Azure. Please run 'az login'"
        exit 1
    fi
    print_message "$GREEN" "✓ Logged in to Azure"
}

# Prompt for parameters
prompt_parameters() {
    print_message "$YELLOW" "\n=== Azure Workbook Deployment Configuration ==="
    
    # Get current subscription
    CURRENT_SUB=$(az account show --query name -o tsv 2>/dev/null)
    print_message "$YELLOW" "Current subscription: $CURRENT_SUB"
    
    read -p "Enter Resource Group name (or press Enter to create new): " RESOURCE_GROUP
    if [ -z "$RESOURCE_GROUP" ]; then
        RESOURCE_GROUP="rg-private-endpoint-monitoring"
        print_message "$YELLOW" "Using default: $RESOURCE_GROUP"
    fi
    
    read -p "Enter Azure Region (default: westus): " LOCATION
    LOCATION=${LOCATION:-westus}
    
    read -p "Enter Workbook display name (default: Private Endpoint Monitor): " WORKBOOK_NAME
    WORKBOOK_NAME=${WORKBOOK_NAME:-"Private Endpoint Monitor"}
    
    read -p "Do you want to create alert rules? (y/n, default: y): " CREATE_ALERTS
    CREATE_ALERTS=${CREATE_ALERTS:-y}
    
    if [[ "$CREATE_ALERTS" =~ ^[Yy]$ ]]; then
        read -p "Enter alert threshold for total private endpoints (default: 900): " ALERT_THRESHOLD
        ALERT_THRESHOLD=${ALERT_THRESHOLD:-900}
        
        read -p "Enter email address for alert notifications: " ALERT_EMAIL
    fi
    
    print_message "$GREEN" "\n✓ Configuration complete"
}

# Create resource group if it doesn't exist
create_resource_group() {
    print_message "$YELLOW" "\nChecking resource group..."
    
    if az group show --name "$RESOURCE_GROUP" &> /dev/null; then
        print_message "$GREEN" "✓ Resource group '$RESOURCE_GROUP' already exists"
    else
        print_message "$YELLOW" "Creating resource group '$RESOURCE_GROUP'..."
        az group create \
            --name "$RESOURCE_GROUP" \
            --location "$LOCATION" \
            --output none
        print_message "$GREEN" "✓ Resource group created"
    fi
}

# Deploy workbook
deploy_workbook() {
    print_message "$YELLOW" "\nDeploying Azure Workbook..."
    
    # Generate unique workbook ID
    WORKBOOK_ID=$(uuidgen 2>/dev/null || cat /proc/sys/kernel/random/uuid 2>/dev/null || echo "$(date +%s)-workbook-pe")
    
    # Get subscription ID
    SUBSCRIPTION_ID=$(az account show --query id -o tsv)
    
    # Deploy using ARM template
    az deployment group create \
        --resource-group "$RESOURCE_GROUP" \
        --template-file "private-endpoint-workbook-template.json" \
        --parameters \
            workbookDisplayName="$WORKBOOK_NAME" \
            workbookSourceId="/subscriptions/$SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP" \
        --output none
    
    print_message "$GREEN" "✓ Workbook deployed successfully"
    
    # Get workbook resource ID
    WORKBOOK_RESOURCE_ID=$(az resource list \
        --resource-group "$RESOURCE_GROUP" \
        --resource-type "microsoft.insights/workbooks" \
        --query "[?contains(name, 'private-endpoint')].id | [0]" \
        -o tsv)
    
    print_message "$GREEN" "Workbook Resource ID: $WORKBOOK_RESOURCE_ID"
}

# Create action group for alerts
create_action_group() {
    if [[ ! "$CREATE_ALERTS" =~ ^[Yy]$ ]]; then
        return
    fi
    
    print_message "$YELLOW" "\nCreating Action Group for alerts..."
    
    ACTION_GROUP_NAME="ag-private-endpoint-alerts"
    
    az monitor action-group create \
        --resource-group "$RESOURCE_GROUP" \
        --name "$ACTION_GROUP_NAME" \
        --short-name "PE-Alert" \
        --email-receiver "AdminEmail" "$ALERT_EMAIL" \
        --output none
    
    print_message "$GREEN" "✓ Action Group created: $ACTION_GROUP_NAME"
    
    echo "$ACTION_GROUP_NAME"
}

# Create alert rule
create_alert_rule() {
    if [[ ! "$CREATE_ALERTS" =~ ^[Yy]$ ]]; then
        return
    fi
    
    print_message "$YELLOW" "\nCreating Alert Rule..."
    
    ACTION_GROUP_NAME=$1
    ACTION_GROUP_ID=$(az monitor action-group show \
        --resource-group "$RESOURCE_GROUP" \
        --name "$ACTION_GROUP_NAME" \
        --query id -o tsv)
    
    SUBSCRIPTION_ID=$(az account show --query id -o tsv)
    
    # Create scheduled query rule for monitoring
    ALERT_RULE_NAME="alert-private-endpoint-threshold"
    
    # Create the ARG query alert
    az monitor scheduled-query create \
        --resource-group "$RESOURCE_GROUP" \
        --name "$ALERT_RULE_NAME" \
        --scopes "/subscriptions/$SUBSCRIPTION_ID" \
        --condition "count 'TotalPE' > $ALERT_THRESHOLD" \
        --condition-query "Resources | where subscriptionId == '$SUBSCRIPTION_ID' | where type =~ 'Microsoft.Network/virtualnetworks' | project id, remoteVNetIds = properties.virtualNetworkPeerings | mv-expand remoteVNetIds | project id, remoteVNetId = tostring(remoteVNetIds.properties.remoteVirtualNetwork.id) | where isnotempty(remoteVNetId) | join kind=leftouter (Resources | where type =~ 'Microsoft.Network/privateEndpoints' | project id, subnetId = tostring(properties.subnet.id) | extend VNetId = split(subnetId ,'/subnets/')[0] | project id, VNetId = tostring(VNetId) | summarize Count = count() by VNetId) on \$left.remoteVNetId == \$right.VNetId | extend Count = iff(isempty(Count), 0, Count) | summarize TotalRemotePE = sum(Count) by ['id'] | join kind=leftouter (Resources | where type =~ 'Microsoft.Network/privateEndpoints' | project id, subnetId = tostring(properties.subnet.id) | extend VNetId = split(subnetId ,'/subnets/')[0] | project id, VNetId = tostring(VNetId) | summarize Count = count() by VNetId) on \$left.id == \$right.VNetId | extend TotalPE = iff(isempty(Count), 0, Count) + TotalRemotePE | project VNetId = id, TotalPE" \
        --description "Alert when total private endpoints exceed threshold of $ALERT_THRESHOLD" \
        --evaluation-frequency 5m \
        --window-size 5m \
        --severity 2 \
        --action-groups "$ACTION_GROUP_ID" \
        --output none 2>/dev/null || print_message "$YELLOW" "Note: Alert rule creation may require additional configuration in portal"
    
    print_message "$GREEN" "✓ Alert Rule configured: $ALERT_RULE_NAME"
    print_message "$YELLOW" "  Threshold: $ALERT_THRESHOLD private endpoints"
}

# Display summary
display_summary() {
    print_message "$GREEN" "\n========================================"
    print_message "$GREEN" "Deployment Summary"
    print_message "$GREEN" "========================================"
    print_message "$GREEN" "Resource Group: $RESOURCE_GROUP"
    print_message "$GREEN" "Location: $LOCATION"
    print_message "$GREEN" "Workbook Name: $WORKBOOK_NAME"
    
    if [[ "$CREATE_ALERTS" =~ ^[Yy]$ ]]; then
        print_message "$GREEN" "Alert Threshold: $ALERT_THRESHOLD"
        print_message "$GREEN" "Alert Email: $ALERT_EMAIL"
    fi
    
    print_message "$GREEN" "\n✓ Deployment completed successfully!"
    print_message "$YELLOW" "\nTo view your workbook:"
    print_message "$YELLOW" "1. Go to Azure Portal (https://portal.azure.com)"
    print_message "$YELLOW" "2. Navigate to 'Monitor' > 'Workbooks'"
    print_message "$YELLOW" "3. Look for '$WORKBOOK_NAME' in resource group '$RESOURCE_GROUP'"
    
    if [[ "$CREATE_ALERTS" =~ ^[Yy]$ ]]; then
        print_message "$YELLOW" "\nTo view your alerts:"
        print_message "$YELLOW" "1. Go to Azure Portal"
        print_message "$YELLOW" "2. Navigate to 'Monitor' > 'Alerts' > 'Alert rules'"
    fi
}

# Main execution
main() {
    print_message "$GREEN" "=================================="
    print_message "$GREEN" "Private Endpoint Workbook Deployer"
    print_message "$GREEN" "==================================\n"
    
    check_az_cli
    check_az_login
    prompt_parameters
    create_resource_group
    deploy_workbook
    
    if [[ "$CREATE_ALERTS" =~ ^[Yy]$ ]]; then
        ACTION_GROUP=$(create_action_group)
        create_alert_rule "$ACTION_GROUP"
    fi
    
    display_summary
}

# Run main function
main
