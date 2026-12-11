#Requires -Version 7.2
<#
.SYNOPSIS
Copilot Azure identity provisioning is disabled for this scenario.
.DESCRIPTION
Copilot repairs repository data through a human-assigned issue and does not
need Azure credentials. Never overwrite repository-wide agent credentials.
#>
[CmdletBinding()]
param([Parameter(Mandatory, Position = 0)][string]$Action)
throw 'No Copilot Azure identity is provisioned or required by this scenario.'
