@{
    ModuleVersion     = '0.1.0'
    GUID              = 'a3e7b5c1-4f82-4d91-b6e3-9c2a0d3f8e71'
    Author            = 'Blue Billywig'
    CompanyName       = 'Blue Billywig'
    Copyright         = '(c) Blue Billywig. MIT License.'
    Description       = 'PowerShell module for the Blue Billywig Streaming API (SAPI)'
    PowerShellVersion = '7.0'
    RootModule        = 'BBSapi.psm1'
    FunctionsToExport = @(
        # Connection
        'Connect-BBSapi', 'Disconnect-BBSapi', 'Get-BBSapiToken',
        # Entity CRUD
        'Get-BBSapiEntity', 'Get-BBSapiEntityList', 'Search-BBSapi',
        'New-BBSapiEntity', 'Set-BBSapiEntity', 'Remove-BBSapiEntity',
        'Invoke-BBSapiAction', 'Invoke-BBSapiEntityAction',
        'Get-BBSapiVersions', 'Invoke-BBSapiRawRequest',
        # Analytics
        'Get-BBSapiAnalyticsViews', 'Get-BBSapiAnalyticsRange',
        'Get-BBSapiAnalyticsInits', 'Get-BBSapiTopVideos',
        'Get-BBSapiUniqueViewers', 'Get-BBSapiAdStats',
        'Get-BBSapiViewcountReach',
        # Upload
        'Send-BBSapiFile', 'New-BBSapiMediaClip'
    )
    CmdletsToExport   = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags         = @('BlueBillywig', 'SAPI', 'Video', 'OVP', 'Streaming', 'Analytics')
            LicenseUri   = 'https://github.com/bluebillywig/bb-sapi-powershell/blob/main/LICENSE'
            ProjectUri   = 'https://github.com/bluebillywig/bb-sapi-powershell'
            ReleaseNotes = 'Initial release: entity CRUD, analytics, version history, TUS upload.'
        }
    }
}
