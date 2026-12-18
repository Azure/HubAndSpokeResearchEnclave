param namingStructure string
param location string = resourceGroup().location
param tags object
param desktopAppGroupFriendlyName string
param workspaceFriendlyName string
param remoteAppApplicationGroupInfo remoteAppApplicationGroup[] = []

param sessionHostResourceGroupName string = resourceGroup().name

@description('Entra ID object ID of the user or group to be assigned to the Desktop Virtualization User (dvu) role.')
param userObjectIds string[] = []

@description('Entra ID object ID of the user or group to be assigned to the Virtual Machine Administrator Login (vmal) role, if using Entra ID join.')
param adminObjectId string

@description('RBAC role definitions. Must contain the following roles: DesktopVirtualizationUser, VirtualMachineUserLogin, VirtualMachineAdministratorLogin.')
param roles roleDefinitions

param useSessionHostConfiguration bool = false // Defaults to false for backward compatibility.

param usePrivateLinkForHostPool bool
param privateEndpointSubnetId string
@description('The Azure resource ID of the private DNS zone for privatelink.wvd.microsoft.com.')
param privateLinkDnsZoneId string

param deploymentNameStructure string
param deploymentTime string = utcNow()

param deployDesktopAppGroup bool = true

@allowed(['ad', 'entraID'])
param logonType string

param useResourceTypeAbbreviations 'new' | 'old' = 'old'

// Parameters for Session Host Configuration Support
param sessionHostSize string
param adOuPath string?
param adDomainFqdn string?
param intuneEnrollment bool = false
param imageReference imageReferenceType?
param subnetId string?
param domainJoinCredentialKeyVaultSecretUris credentialKeyVaultSecretUrisType?
param localCredentialKeyVaultSecretUris credentialKeyVaultSecretUrisType?
@maxLength(9)
param vmNamePrefix string?

param sessionHostCount int?

param enableAvmTelemetry bool

/*
 * TYPES
 */

@export()
type remoteAppApplicationGroup = {
  @description('The name of the Remote Application Group.')
  name: string
  @description('The applications included in the group.')
  applications: application[]
  @description('The friendly (display) name of the group.')
  friendlyName: string
}

@export()
type roleDefinitions = {
  DesktopVirtualizationUser: string
  VirtualMachineUserLogin: string
  VirtualMachineAdministratorLogin: string

  *: string
}

import { application } from './remoteAppApplicationGroup.bicep'

import { credentialKeyVaultSecretUrisType } from '../types/credentialKeyVaultSecretUrisType.bicep'

import { imageReferenceType } from '../types/imageReferenceType.bicep'

/*
 * VARIABLES
 */

var resourceTypeAbbreviations = useResourceTypeAbbreviations == 'old'
  ? {
      hostPool: 'hp'
      applicationGroup: 'dag'
      workspace: 'ws'
    }
  : {
      hostPool: 'vdpool'
      applicationGroup: 'vdag'
      workspace: 'vdws'
    }

// Provide common default RDP properties for research workloads
var defaultRdpProperties = 'drivestoredirect:s:0;audiomode:i:0;videoplaybackmode:i:1;redirectclipboard:i:0;redirectprinters:i:0;devicestoredirect:s:0;redirectcomports:i:0;redirectsmartcards:i:1;usbdevicestoredirect:s:0;enablecredsspsupport:i:1;use multimon:i:1;'
var entraIDJoinCustomRdpProperties = (logonType == 'entraID')
  ? 'targetisaadjoined:i:1;enablerdsaadauth:i:1;redirectwebauthn:i:1;'
  : ''
var customRdpProperty = '${defaultRdpProperties}${entraIDJoinCustomRdpProperties}'
var intuneMdmId = '0000000a-0000-0000-c000-000000000000'
var availabilityZones = [for zone in pickZones('Microsoft.Compute', 'virtualMachines', location, 3): int(zone)]

var splitSubnetId = subnetId != null ? split(subnetId!, '/') : ['invalid']
var virtualNetworkResourceId = subnetId != null && length(splitSubnetId) > 8
  ? resourceId(splitSubnetId[4], 'Microsoft.Network/virtualNetworks', splitSubnetId[8])
  : null

/*
 * RESOURCES
 */

resource hostPool 'Microsoft.DesktopVirtualization/hostPools@2026-04-01-preview' = {
  name: replace(namingStructure, '{rtype}', resourceTypeAbbreviations.hostPool)
  location: location
  properties: {
    hostPoolType: 'Pooled'
    loadBalancerType: 'BreadthFirst'
    preferredAppGroupType: deployDesktopAppGroup ? 'Desktop' : 'RailApplications'
    customRdpProperty: customRdpProperty
    // The host pool registration token is only for Standard (not using Session Host Config) host pools
    registrationInfo: !useSessionHostConfiguration
      ? {
          registrationTokenOperation: 'Update'
          expirationTime: dateTimeAdd(deploymentTime, 'PT5H')
        }
      : null
    maxSessionLimit: 25 // TODO: Make this configurable via parameter

    publicNetworkAccess: usePrivateLinkForHostPool ? 'EnabledForClientsOnly' : 'Enabled'

    managementType: useSessionHostConfiguration ? 'Automated' : 'Standard'

    // LATER: Add Start VM On Connect configuration (role config!)
  }
  identity: useSessionHostConfiguration
    ? {
        type: 'SystemAssigned'
      }
    : null
  tags: tags
}

// Create the required role assignments for AVD Session Host Configuration
module avdRbacModule 'avd-rbac.bicep' = if (useSessionHostConfiguration) {
  #disable-next-line BCP334
  name: take(replace(deploymentNameStructure, '{rtype}', 'avd-rbac'), 64)
  params: {
    deploymentNameStructure: deploymentNameStructure
    roles: roles
    enableAvmTelemetry: enableAvmTelemetry

    hostPoolPrincipalId: hostPool.identity.principalId
    hostPoolResourceId: hostPool.id
    domainJoinCredentialKeyVaultSecretUris: domainJoinCredentialKeyVaultSecretUris
    localCredentialKeyVaultSecretUris: localCredentialKeyVaultSecretUris
    sessionHostResourceGroupName: sessionHostResourceGroupName
    virtualNetworkResourceId: virtualNetworkResourceId

    customImageResourceGroupId: imageReference != null && !empty(imageReference.?id) ? imageReference.?id : null
  }
}

// If needed, create a session configuration resource to define the session host configuration for the host pool.
resource sessionHostConfiguration 'Microsoft.DesktopVirtualization/hostPools/sessionHostConfigurations@2026-04-01-preview' = if (useSessionHostConfiguration && imageReference != null) {
  name: 'default'
  parent: hostPool
  properties: {
    vmResourceGroup: sessionHostResourceGroupName
    availabilityZones: availabilityZones
    diskInfo: {
      managedDisk: {
        type: 'Premium_LRS'
      }
    }
    domainInfo: {
      joinType: logonType == 'ad' ? 'ActiveDirectory' : 'AzureActiveDirectory'
      activeDirectoryInfo: logonType == 'ad'
        ? {
            ouPath: adOuPath
            domainCredentials: {
              usernameKeyVaultSecretUri: domainJoinCredentialKeyVaultSecretUris.?username ?? ''
              passwordKeyVaultSecretUri: domainJoinCredentialKeyVaultSecretUris.?password ?? ''
            }
            domainName: adDomainFqdn
          }
        : null
      azureActiveDirectoryInfo: logonType != 'ad'
        ? {
            mdmProviderGuid: intuneEnrollment ? intuneMdmId : ''
          }
        : null
    }
    vmTags: tags
    vmLocation: location
    imageInfo: {
      type: imageReference.?id != null ? 'Custom' : 'Marketplace'
      marketplaceInfo: imageReference.?id == null
        ? {
            publisher: imageReference.?publisher!
            offer: imageReference.?offer!
            sku: imageReference.?sku!
            exactVersion: imageReference.?version!
          }
        : null
      customInfo: imageReference.?id != null
        ? {
            resourceId: imageReference.?id!
          }
        : null
    }
    networkInfo: {
      subnetId: subnetId!
    }
    vmAdminCredentials: {
      usernameKeyVaultSecretUri: localCredentialKeyVaultSecretUris.?username ?? ''
      passwordKeyVaultSecretUri: localCredentialKeyVaultSecretUris.?password ?? ''
    }

    vmSizeId: sessionHostSize
    vmNamePrefix: vmNamePrefix!
  }
  // Requires explicit dependencies on the role assignments
  dependsOn: [avdRbacModule]
}

var logOffDelay = 5

resource sessionHostManagement 'Microsoft.DesktopVirtualization/hostPools/sessionHostManagements@2026-04-01-preview' = if (useSessionHostConfiguration) {
  name: 'default'
  parent: hostPool
  properties: {
    provisioning: {
      canaryPolicy: 'Always'
      instanceCount: sessionHostCount
      setDrainMode: false
    }
    failedSessionHostCleanupPolicy: 'KeepOne'
    scheduledDateTimeZone: 'UTC'
    update: {
      logOffDelayMinutes: logOffDelay
      maxVmsRemoved: 1
      deleteOriginalVm: false
      logOffMessage: 'Your session will be logged off in ${logOffDelay} minutes for maintenance. Please save your work.'
    }
  }
  dependsOn: [sessionHostConfiguration]
}

resource desktopApplicationGroup 'Microsoft.DesktopVirtualization/applicationGroups@2026-04-01-preview' = if (deployDesktopAppGroup) {
  name: replace(namingStructure, '{rtype}', resourceTypeAbbreviations.applicationGroup)
  location: location
  properties: {
    applicationGroupType: 'Desktop'
    hostPoolArmPath: hostPool.id
    // This isn't actually displayed anywhere; just set here for possible future use
    friendlyName: desktopAppGroupFriendlyName
  }
  tags: tags
}

// Create a role assignment for the user or group to be assigned to the Virtual Machine User Login (vmul) role, if using Entra ID join
resource rgRoleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for userObjectId in userObjectIds: if (logonType == 'entraID') {
    name: guid(resourceGroup().id, userObjectId, roles.VirtualMachineUserLogin)
    properties: {
      roleDefinitionId: roles.VirtualMachineUserLogin
      principalId: userObjectId
    }
  }
]

// Create a role assignment for the admins to be assigned to the Virtual Machine Administrator Login role, if using Entra ID join
resource rgAdminRoleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (logonType == 'entraID') {
  name: guid(resourceGroup().id, adminObjectId, roles.VirtualMachineAdministratorLogin)
  properties: {
    roleDefinitionId: roles.VirtualMachineAdministratorLogin
    principalId: adminObjectId
  }
}

// LATER: Execute deployment script for Update-AzWvdDesktop -ResourceGroupName resourceGroup().name -ApplicationGroupName desktopApplicationGroup.name -Name SessionDesktop -FriendlyName desktopAppGroupFriendlyName

resource dagUserRoleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for userObjectId in userObjectIds: if (logonType == 'entraID') {
    name: guid(desktopApplicationGroup.id, userObjectId, roles.DesktopVirtualizationUser)
    scope: desktopApplicationGroup
    properties: {
      roleDefinitionId: roles.DesktopVirtualizationUser
      principalId: userObjectId
    }
  }
]

// TODO: Role assignment for admins required?
// resource dagAdminRoleAssignments 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
//   for appGroup in remoteAppApplicationGroupInfo: if (!empty(adminObjectId)) {
//     name: guid(
//       desktopApplicationGroup.id,
//       remoteAppApplicationGroupsModule[0].outputs.id,
//       roles.DesktopVirtualizationUser
//     )
//     scope: desktopApplicationGroup
//     properties: {
//       roleDefinitionId: roles.DesktopVirtualizationUser
//       principalId: adminObjectId
//     }
//   }
// ]

module remoteAppApplicationGroupsModule 'remoteAppApplicationGroup.bicep' = [
  for appGroup in remoteAppApplicationGroupInfo: {
    #disable-next-line BCP334
    name: take(
      replace(deploymentNameStructure, '{rtype}', '${resourceTypeAbbreviations.applicationGroup}-${appGroup.name}'),
      64
    )
    params: {
      name: replace(namingStructure, '{rtype}', appGroup.name)
      location: location
      tags: tags
      applications: appGroup.applications
      friendlyName: appGroup.friendlyName
      hostPoolId: hostPool.id

      principalObjectIds: userObjectIds
      roleDefinitionId: roles.DesktopVirtualizationUser
    }
  }
]

var desktopApplicationGroupId = deployDesktopAppGroup ? [desktopApplicationGroup.id] : []
var expectedRemoteAppApplicationGroupIds = [
  for appGroup in remoteAppApplicationGroupInfo: '${resourceGroup().id}/providers/Microsoft.DesktopVirtualization/applicationgroups/${replace(namingStructure, '{rtype}', appGroup.name)}'
]
var allApplicationGroupIds = concat(desktopApplicationGroupId, expectedRemoteAppApplicationGroupIds)

// Create a Azure Virtual Desktop workspace and assign all application groups to it
resource workspace 'Microsoft.DesktopVirtualization/workspaces@2026-04-01-preview' = {
  name: replace(namingStructure, '{rtype}', resourceTypeAbbreviations.workspace)
  location: location
  properties: {
    applicationGroupReferences: allApplicationGroupIds
    friendlyName: workspaceFriendlyName
  }
  // Dependency must be explicit because the allApplicationGroupIds array isn't created from the application groups module
  dependsOn: [remoteAppApplicationGroupsModule]
  tags: tags
}

resource privateEndpoint 'Microsoft.Network/privateEndpoints@2023-04-01' = if (usePrivateLinkForHostPool) {
  name: replace(namingStructure, '{rtype}', '${resourceTypeAbbreviations.hostPool}-pep')
  location: location
  tags: tags
  properties: {
    subnet: {
      id: privateEndpointSubnetId
    }
    privateLinkServiceConnections: [
      {
        name: replace(namingStructure, '{rtype}', '${resourceTypeAbbreviations.hostPool}-pep')
        properties: {
          privateLinkServiceId: hostPool.id
          groupIds: [
            'connection'
          ]
        }
      }
    ]
  }
}

resource privateEndpointDnsGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2025-09-01' = if (usePrivateLinkForHostPool) {
  name: 'default'
  parent: privateEndpoint
  properties: {
    privateDnsZoneConfigs: [
      {
        name: replace('privatelink.wvd.microsoft.com', '.', '-')
        properties: {
          privateDnsZoneId: privateLinkDnsZoneId
        }
      }
    ]
  }
}

output hostPoolRegistrationToken string? = !useSessionHostConfiguration
  ? hostPool.properties.registrationInfo.token
  : null
output hostPoolName string = hostPool.name
output sessionHostConfigurationVersion string? = useSessionHostConfiguration
  ? sessionHostConfiguration!.properties.version
  : null
