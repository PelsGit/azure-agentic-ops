#Requires -Version 7.2
<#
.SYNOPSIS
This scenario uses human-reviewed pull requests to main, not a resettable demo branch.
#>
[CmdletBinding()]
param([Parameter(Mandatory, Position = 0)][string]$Action)
throw 'No branch, tag, issue or PR reset is supported. Use a human-reviewed scenario route PR to main.'
