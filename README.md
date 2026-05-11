# workbook_PrivateEP_Monitoring
 Azure Workbook that monitors private endpoint usage across virtual networks and prevents deployment failures by alerting before hitting Azure limits. Tracks 1,000 per-VNet and critical 4,000 combined peered VNet limits. Auto-detects HSPE (5x higher limits). Multi-tier warnings 🟢🟡🟠🔴. Free. Deploy in 5 minutes.

 
## How to use 

```bash
# Make the script executable
chmod +x deploy-private-endpoint-workbook.sh

# Run the script
./deploy-private-endpoint-workbook.sh
```

## Overview

The workbook provides real-time monitoring of:
- **Total Private Endpoints per VNet**: Number of private endpoints in each virtual network
- **Private Endpoints in Peered VNets**: Count across all peered virtual networks
- **Combined Totals**: Aggregate view of private endpoints including peered networks
- **4,000 Peered Limit Tracking**: Critical alerts when VNets reach 4,000 combined endpoints across peered networks
- **Threshold Warnings**: Visual indicators when approaching limits

## Azure Resource Graph Query

The solution uses the official Azure Resource Graph query from Microsoft documentation:

```kusto
Resources
| where subscriptionId == "<yourSubscriptionIDHere>"
| where type =~ 'Microsoft.Network/virtualnetworks'
| project id, remoteVNetIds = properties.virtualNetworkPeerings
| mv-expand remoteVNetIds
| project id, remoteVNetId = tostring(remoteVNetIds.properties.remoteVirtualNetwork.id)
| where isnotempty(remoteVNetId)
| join kind=leftouter (
    Resources
    | where type =~ 'Microsoft.Network/privateEndpoints'
    | project id, subnetId = tostring(properties.subnet.id)
    | extend VNetId = split(subnetId ,'/subnets/')[0]
    | project id, VNetId = tostring(VNetId)
    | summarize Count = count() by VNetId) 
    on $left.remoteVNetId == $right.VNetId
| extend Count = iff(isempty(Count), 0, Count)
| summarize TotalRemotePE = sum(Count) by ['id']
| join kind=leftouter (
    Resources
    | where type =~ 'Microsoft.Network/privateEndpoints'
    | project id, subnetId = tostring(properties.subnet.id)
    | extend VNetId = split(subnetId ,'/subnets/')[0]
    | project id, VNetId = tostring(VNetId)
    | summarize Count = count() by VNetId) 
    on $left.id == $right.VNetId
| extend TotalPE = iff(isempty(Count), 0, Count) + TotalRemotePE
| project VNetId = id, TotalPE
| order by TotalPE desc
| order by ['VNetId'] asc
```
### Permissions Required
- `Microsoft.Insights/workbooks/write` - To create workbooks
- `Microsoft.Resources/deployments/write` - To deploy ARM templates
- `Microsoft.Monitor/actionGroups/write` - For alert configuration (optional)
- `Microsoft.Monitor/scheduledQueryRules/write` - For alert rules (optional)

## Workbook Features

### 1. Critical 4,000 Limit Status Tile
- **Primary Alert**: Shows VNets at or exceeding the critical 4,000 combined peered VNet limit
- Displays count of VNets above 4,000 and approaching (3,500-3,999)
- Color-coded status:
  - 🔴 **CRITICAL**: One or more VNets ≥ 4,000 combined endpoints
  - 🟠 **WARNING**: VNets approaching 4,000 (3,500-3,999)
  - 🟡 **Caution**: Monitor individual VNet limits
  - 🟢 **Healthy**: All VNets below thresholds

### 2. VNets Approaching/Exceeding 4,000 Table
- **Focused view** of VNets with ≥ 3,500 combined endpoints
- Shows local PE count, peered PE count, and total
- Percentage of 4,000 limit (e.g., 95% = 3,800 endpoints)
- Action-oriented limit status column

### 3. All Virtual Networks Summary (Table)
Columns:
- Virtual Network (clickable resource link)
- PE in VNet (individual count)
- PE in Peered VNets (aggregated from peers)
- Total Combined PE (sum of both)
- Status indicator:
  - 🔴 ≥ 4,000 (CRITICAL - exceeds peered limit)
  - 🟠 3,500-3,999 (WARNING - approaching peered limit)
  - 🟡 1,000-3,499 (CAUTION - monitor growth)
  - 🟢 < 1,000 (HEALTHY)

### 3. Bar Chart Visualization
- Top VNets by total private endpoint count
- Quick visual identification of high-usage networks

### 4. Top 10 VNets
- Quick reference table for highest private endpoint concentrations

## Configuring Alerts

### Automatic Alert Configuration

If you chose to create alerts during deployment, the script automatically configures:

- **Action Group**: Email notifications to your specified address
- **Alert Rule**: Triggers when private endpoint count exceeds threshold

### Manual Alert Configuration

To manually create alerts:

1. Go to **Monitor** > **Alerts** > **Create alert rule**
2. **Scope**: Select your subscription
3. **Condition**: 
   - Signal type: Custom log search
   - Use the Azure Resource Graph query from this workbook
4. **Alert logic**:
   - Operator: Greater than
   - Threshold value: 900 (or your preferred limit)
5. **Actions**: Select or create an action group for notifications
6. **Alert rule details**:
   - Severity: Warning (2) or Error (1)
   - Enable rule upon creation: Yes

### Recommended Alert Thresholds

| Threshold | Purpose | Severity | Priority |
|-----------|---------|----------|----------|
| **3,500** | **Warning - 87.5% of 4K peered limit** | **Warning (2)** | **HIGH** |
| **3,800** | **Critical - 95% of 4K peered limit** | **Error (1)** | **CRITICAL** |
| **4,000** | **EXCEEDED - 4K peered limit reached** | **Critical (0)** | **URGENT** |
| 900 | Warning - Approaching 1K per-VNet limit | Warning (2) | Medium |
| 1,000 | Critical - Per-VNet standard limit | Error (1) | High |
| 4,500 | Warning - Approaching 5K high-scale limit | Warning (2) | Medium |

## Understanding Private Endpoint Limits

### ⚠️ CRITICAL: The 4,000 Peered VNet Limit

**Most Important Limit**: When you have VNets with peering relationships (hub-and-spoke topology), the total combined private endpoints across all peered VNets cannot exceed **4,000** (standard) or **20,000** (high-scale).

**Example Scenario**:
- Hub VNet: 500 private endpoints
- Spoke VNet 1 (peered to hub): 1,200 private endpoints
- Spoke VNet 2 (peered to hub): 1,500 private endpoints
- Spoke VNet 3 (peered to hub): 1,000 private endpoints
- **Total Combined**: 4,200 private endpoints ❌ **EXCEEDS 4,000 LIMIT**

This workbook specifically monitors this scenario and provides early warnings at 3,500 (87.5%) and critical alerts at 3,800 (95%).

### Standard Limits
- **Per VNet**: 1,000 private endpoints
- **Across Peered VNets**: **4,000 private endpoints** ⚠️ **CRITICAL LIMIT**

### High Scale Private Endpoints
- **Per VNet**: 5,000 private endpoints
- **Across Peered VNets**: 20,000 private endpoints

To enable High Scale Private Endpoints:

```bash
# Using Azure CLI
az network vnet update \
  --resource-group <resource-group> \
  --name <vnet-name> \
  --set privateEndpointVNetPolicies=Basic
```

```powershell
# Using PowerShell
$vnet = Get-AzVirtualNetwork -ResourceGroupName <resource-group> -Name <vnet-name>
$vnet.PrivateEndpointVNetPolicies = "Basic"
$vnet | Set-AzVirtualNetwork
