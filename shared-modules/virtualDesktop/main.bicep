targetScope = 'subscription'

param resourceGroupName string

param adminObjectId string
param userObjectIds string[]
param deploymentNameStructure string
param desktopAppGroupFriendlyName string
param logonType string
param privateLinkDnsZoneId string = ''
param workspaceFriendlyName string
param namingStructure string
param usePrivateLinkForHostPool bool = true
param privateEndpointSubnetId string

param computeSubnetId string

param useSessionHostConfiguration bool = false // Defaults to false for backward compatibility.

param sessionHostCount int = 0
param sessionHostNamePrefix string
param sessionHostSize string

param adDomainJoinInfo activeDirectoryDomainInfo?

@secure()
param sessionHostLocalAdminUsername string
@secure()
param sessionHostLocalAdminPassword string

@description('Required when using CMK.')
param diskEncryptionSetId string = ''

param useCMK bool

param recoveryServicesVaultId string
param backupPolicyName string

param roles object
param location string
param tags object

param enableAvmTelemetry bool

param sessionHostResourceGroupName string = resourceGroupName

param useResourceTypeAbbreviations 'old' | 'new' = 'old'

// Session Host configuration only
param domainJoinCredentialKeyVaultSecretUris credentialKeyVaultSecretUrisType?
param localCredentialKeyVaultSecretUris credentialKeyVaultSecretUrisType?

param imageReference imageReferenceType?

import { credentialKeyVaultSecretUrisType } from '../types/credentialKeyVaultSecretUrisType.bicep'
import { activeDirectoryDomainInfo } from '../types/activeDirectoryDomainInfo.bicep'
import { imageReferenceType } from '../types/imageReferenceType.bicep'

resource resourceGroup 'Microsoft.Resources/resourceGroups@2025-04-01' = {
  name: resourceGroupName
  location: location
  tags: tags
}

resource sessionHostResourceGroup 'Microsoft.Resources/resourceGroups@2023-07-01' = if (resourceGroupName != sessionHostResourceGroupName) {
  name: sessionHostResourceGroupName
  location: location
  tags: tags
}

// This module deploys the AVD infrastructure:
// - Host pool
// - Application group(s)
// - Workspace
// In case of Session Host Configuration, it also deploys the session hosts.
module avdModule 'avd.bicep' = {
  scope: resourceGroup
  #disable-next-line BCP334
  name: take(replace(deploymentNameStructure, '{rtype}', 'avd'), 64)
  params: {
    location: location
    adminObjectId: adminObjectId
    deploymentNameStructure: deploymentNameStructure
    desktopAppGroupFriendlyName: desktopAppGroupFriendlyName
    logonType: logonType
    namingStructure: namingStructure
    privateEndpointSubnetId: privateEndpointSubnetId
    privateLinkDnsZoneId: privateLinkDnsZoneId
    roles: roles
    tags: tags
    workspaceFriendlyName: workspaceFriendlyName
    usePrivateLinkForHostPool: usePrivateLinkForHostPool
    userObjectIds: userObjectIds

    useSessionHostConfiguration: useSessionHostConfiguration
    sessionHostSize: sessionHostSize
    adDomainFqdn: adDomainJoinInfo.?adDomainFqdn
    adOuPath: adDomainJoinInfo.?adOuPath
    domainJoinCredentialKeyVaultSecretUris: domainJoinCredentialKeyVaultSecretUris
    localCredentialKeyVaultSecretUris: localCredentialKeyVaultSecretUris
    subnetId: computeSubnetId
    vmNamePrefix: useSessionHostConfiguration ? take(sessionHostNamePrefix, 9) : null
    sessionHostCount: sessionHostCount
    sessionHostResourceGroupName: sessionHostResourceGroup.?name ?? sessionHostResourceGroupName // Creates an implicit dependency when a separate RG is deployed
    imageReference: imageReference

    useResourceTypeAbbreviations: useResourceTypeAbbreviations

    enableAvmTelemetry: enableAvmTelemetry
  }
}

var useADDomainInformation = (logonType == 'ad')

// This module deploys the session hosts if the Session Host Configuration is not used
// and the sessionHostCount is greater than 0.
module sessionHostModule 'sessionHosts.bicep' = if (!useSessionHostConfiguration && imageReference != null && sessionHostCount > 0) {
  scope: az.resourceGroup(sessionHostResourceGroupName)
  name: take(replace(deploymentNameStructure, '{rtype}', 'avd-sh'), 64)
  params: {
    namingStructure: namingStructure
    subnetId: computeSubnetId
    tags: tags
    location: location
    diskEncryptionSetId: useCMK ? diskEncryptionSetId : ''

    hostPoolName: avdModule.outputs.hostPoolName
    hostPoolToken: avdModule.outputs.?hostPoolRegistrationToken

    vmLocalAdminPassword: sessionHostLocalAdminPassword
    vmLocalAdminUsername: sessionHostLocalAdminUsername

    vmCount: sessionHostCount
    vmNamePrefix: sessionHostNamePrefix
    vmSize: sessionHostSize

    logonType: logonType
    ADDomainInfo: useADDomainInformation ? adDomainJoinInfo : null

    deploymentNameStructure: deploymentNameStructure
    recoveryServicesVaultId: recoveryServicesVaultId
    backupPolicyName: backupPolicyName
    imageReference: imageReference!
  }
}
