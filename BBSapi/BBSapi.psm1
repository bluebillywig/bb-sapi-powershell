#Requires -Version 7.0
<#
.SYNOPSIS
    Blue Billywig SAPI PowerShell module.

.DESCRIPTION
    Provides cmdlets for the Blue Billywig Streaming API (SAPI): entity CRUD,
    analytics, version history, and TUS file upload.

    Authentication uses HOTP (HMAC-SHA1, 120-second window) — the same scheme
    as the PHP SDK, Python SDK, and MCP server.

.EXAMPLE
    Connect-BBSapi -BaseUrl 'https://mypub.bbvms.com' -SharedSecret '123-abc123'
    Get-BBSapiEntity -Entity mediaclip -Id 12345
    Get-BBSapiAnalyticsViews -EntityType mediaclip -FromDate '2026-01-01' -ToDate '2026-03-31'
#>

Set-StrictMode -Version Latest

# ---------------------------------------------------------------------------
# Module state
# ---------------------------------------------------------------------------

$script:Session = $null   # set by Connect-BBSapi

# ---------------------------------------------------------------------------
# Internal helpers
# ---------------------------------------------------------------------------

function Get-HotpToken {
    <#
    .SYNOPSIS Returns the rpctoken value for the current 120-second window.
    #>
    param(
        [string]$SharedSecret,
        [long]$Timestamp = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    )
    $parts    = $SharedSecret -split '-', 2
    $id       = $parts[0]
    $secret   = $parts[1]
    $counter  = [long][Math]::Floor($Timestamp / 120)   # a cast alone rounds to the nearest window

    # Pack counter as 8-byte big-endian (equivalent to struct.pack(">Q", counter))
    $counterBytes = [BitConverter]::GetBytes($counter)
    if ([BitConverter]::IsLittleEndian) { [Array]::Reverse($counterBytes) }

    $keyBytes = [System.Text.Encoding]::UTF8.GetBytes($secret)
    $hmac     = [System.Security.Cryptography.HMACSHA1]::new($keyBytes)
    $hashHex  = ([BitConverter]::ToString($hmac.ComputeHash($counterBytes))).Replace('-', '').ToLower()
    return "$id-$hashHex"
}

function Get-AuthHeaders {
    <#
    .SYNOPSIS Returns a hashtable with the rpctoken authentication header.
    #>
    Assert-Connected
    return @{ rpctoken = Get-HotpToken -SharedSecret $script:Session.SharedSecret }
}

function Assert-Connected {
    if ($null -eq $script:Session) {
        throw "Not connected. Run Connect-BBSapi first."
    }
}

function Invoke-SapiRequest {
    <#
    .SYNOPSIS Sends an authenticated SAPI request and returns the parsed response.
    #>
    param(
        [string]$Method  = 'GET',
        [string]$Path,
        [hashtable]$QueryParams = @{},
        [object]$Body    = $null
    )
    Assert-Connected

    $uri     = "$($script:Session.BaseUrl)$Path"
    $headers = Get-AuthHeaders
    $headers['Accept'] = 'application/json'

    $params = @{
        Method  = $Method
        Uri     = $uri
        Headers = $headers
    }
    if ($QueryParams.Count -gt 0) {
        $qs  = ($QueryParams.GetEnumerator() | ForEach-Object {
            "$([Uri]::EscapeDataString($_.Key))=$([Uri]::EscapeDataString($_.Value))"
        }) -join '&'
        $params['Uri'] = "$uri`?$qs"
    }
    if ($null -ne $Body) {
        $params['Body']        = ($Body | ConvertTo-Json -Depth 10 -Compress)
        $params['ContentType'] = 'application/json'
    }

    try {
        $response = Invoke-RestMethod @params -ErrorAction Stop
        return $response
    }
    catch [Microsoft.PowerShell.Commands.HttpResponseException] {
        $status = [int]$_.Exception.Response.StatusCode
        $msg    = $_.Exception.Message
        switch ($status) {
            401 { throw [System.Exception]"SAPI auth error (401 Unauthorized): $msg" }
            403 { throw [System.Exception]"SAPI auth error (403 Forbidden): $msg" }
            404 { throw [System.Exception]"SAPI not found (404): $msg" }
            default { throw [System.Exception]"SAPI HTTP $status`: $msg" }
        }
    }
}

function Invoke-AnalyticsRequest {
    <#
    .SYNOPSIS Sends an authenticated request to the analytics API.
    #>
    param(
        [string]$Path,
        [hashtable]$QueryParams = @{}
    )
    $result = Invoke-SapiRequest -Method GET -Path "/sapi/analytics/$Path" -QueryParams $QueryParams
    if ($result.PSObject.Properties['success'] -and $result.success -eq $false) {
        throw "Analytics API error: $($result.error)"
    }
    return $result
}

# ---------------------------------------------------------------------------
# Connection
# ---------------------------------------------------------------------------

function Connect-BBSapi {
    <#
    .SYNOPSIS
        Establishes a SAPI session for use by all other cmdlets.

    .DESCRIPTION
        Stores the base URL and shared secret in module state. All subsequent
        cmdlets use this session automatically.

    .PARAMETER BaseUrl
        Publication base URL, e.g. 'https://mypub.bbvms.com'.

    .PARAMETER SharedSecret
        HOTP shared secret in '{id}-{hex_secret}' format.
        Obtain from Account Settings → API Keys → Show Secret.

    .EXAMPLE
        Connect-BBSapi -BaseUrl 'https://mypub.bbvms.com' -SharedSecret '123-abc...'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$SharedSecret
    )
    if ($SharedSecret -notmatch '-') {
        throw "SharedSecret must be in '{id}-{hex_secret}' format."
    }
    $script:Session = [PSCustomObject]@{
        BaseUrl      = $BaseUrl.TrimEnd('/')
        SharedSecret = $SharedSecret
    }
    Write-Verbose "Connected to $($script:Session.BaseUrl)"
}

function Disconnect-BBSapi {
    <#
    .SYNOPSIS Clears the active SAPI session.
    #>
    $script:Session = $null
    Write-Verbose "Disconnected."
}

function Get-BBSapiToken {
    <#
    .SYNOPSIS Returns the current HOTP rpctoken (useful for curl/scripts).
    #>
    Assert-Connected
    return Get-HotpToken -SharedSecret $script:Session.SharedSecret
}

# ---------------------------------------------------------------------------
# Generic entity operations
# ---------------------------------------------------------------------------

function Get-BBSapiEntity {
    <#
    .SYNOPSIS Fetches a single entity by type and ID.

    .EXAMPLE
        Get-BBSapiEntity -Entity mediaclip -Id 12345
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Entity,
        [Parameter(Mandatory)][string]$Id,
        [hashtable]$Params = @{}
    )
    Invoke-SapiRequest -Path "/sapi/$Entity/$Id" -QueryParams $Params
}

function Get-BBSapiEntityList {
    <#
    .SYNOPSIS Lists entities with optional filtering, sorting, and pagination.

    .EXAMPLE
        Get-BBSapiEntityList -Entity mediaclip -Limit 20 -Sort 'createddate DESC' -Filters @{status='published'}
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Entity,
        [int]$Limit   = 0,
        [int]$Offset  = 0,
        [string]$Sort = '',
        [hashtable]$Filters = @{},
        [hashtable]$Params  = @{}
    )
    $q = @{}
    if ($Limit  -gt 0)  { $q['limit']  = "$Limit" }
    if ($Offset -gt 0)  { $q['offset'] = "$Offset" }
    if ($Sort)          { $q['sort']   = $Sort }
    foreach ($kv in $Filters.GetEnumerator()) { $q[$kv.Key] = $kv.Value }
    foreach ($kv in $Params.GetEnumerator())  { $q[$kv.Key] = $kv.Value }
    Invoke-SapiRequest -Path "/sapi/$Entity" -QueryParams $q
}

function Search-BBSapi {
    <#
    .SYNOPSIS Full-text search using Solr query syntax.

    .EXAMPLE
        Search-BBSapi -Query 'title:football' -EntityType MediaClip -Limit 10
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [string]$EntityType = '',
        [int]$Limit    = 0,
        [int]$Offset   = 0,
        [string]$Fields = '',
        [hashtable]$Filters = @{}
    )
    $q = @{ q = $Query }
    if ($EntityType) { $q['className[]'] = $EntityType }
    if ($Limit  -gt 0)  { $q['limit']  = "$Limit" }
    if ($Offset -gt 0)  { $q['offset'] = "$Offset" }
    if ($Fields)        { $q['fields'] = $Fields }
    foreach ($kv in $Filters.GetEnumerator()) { $q[$kv.Key] = $kv.Value }
    Invoke-SapiRequest -Path "/papi/search" -QueryParams $q
}

function New-BBSapiEntity {
    <#
    .SYNOPSIS Creates a new entity.

    .EXAMPLE
        New-BBSapiEntity -Entity mediaclip -Data @{title='My Video'; status='draft'}
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Entity,
        [Parameter(Mandatory)][hashtable]$Data,
        [hashtable]$Params = @{}
    )
    Invoke-SapiRequest -Method POST -Path "/sapi/$Entity/new" -Body $Data -QueryParams $Params
}

function Set-BBSapiEntity {
    <#
    .SYNOPSIS Updates an existing entity.

    .DESCRIPTION
        SAPI does not keep every field that is left out. For a playlist, send at least listtype,
        status, cat and the contents (items or the query) with every update; for a channel, send
        status (see the README).

    .EXAMPLE
        Set-BBSapiEntity -Entity mediaclip -Id 12345 -Data @{title='New Title'}
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Entity,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][hashtable]$Data,
        [hashtable]$Params = @{}
    )
    $body = $Data
    # SAPI serves these with its playlist controller, which creates a new playlist when the body
    # has no id, whatever the URL says.
    if ($Entity -in 'playlist', 'mediacliplist', 'cliplist', 'preset') {
        $body = $Data.Clone()
        $body.Remove('id')   # first: assigning would keep the spelling of an existing 'Id' key
        $body['id'] = $Id
    }
    Invoke-SapiRequest -Method PUT -Path "/sapi/$Entity/$Id" -Body $body -QueryParams $Params
}

function Remove-BBSapiEntity {
    <#
    .SYNOPSIS Deletes an entity (soft delete by default).

    .EXAMPLE
        Remove-BBSapiEntity -Entity mediaclip -Id 12345
        Remove-BBSapiEntity -Entity mediaclip -Id 12345 -Purge
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Entity,
        [Parameter(Mandatory)][string]$Id,
        [switch]$Purge
    )
    if ($PSCmdlet.ShouldProcess("$Entity/$Id", 'Delete')) {
        $q = @{}
        if ($Purge) { $q['purge'] = 'true' }
        Invoke-SapiRequest -Method DELETE -Path "/sapi/$Entity/$Id" -QueryParams $q
    }
}

function Invoke-BBSapiAction {
    <#
    .SYNOPSIS Calls an action on an entity (/sapi/{entity}/{id}/{action}).

    .EXAMPLE
        Invoke-BBSapiAction -Entity mediaclip -Id 12345 -Action publish -Method PUT
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Entity,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Action,
        [string]$Method = 'GET',
        [hashtable]$Data   = $null,
        [hashtable]$Params = @{}
    )
    Invoke-SapiRequest -Method $Method -Path "/sapi/$Entity/$Id/$Action" -Body $Data -QueryParams $Params
}

function Invoke-BBSapiEntityAction {
    <#
    .SYNOPSIS Calls an entity-level action without ID (/sapi/{entity}/{action}).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Entity,
        [Parameter(Mandatory)][string]$Action,
        [string]$Method = 'GET',
        [hashtable]$Data   = $null,
        [hashtable]$Params = @{}
    )
    Invoke-SapiRequest -Method $Method -Path "/sapi/$Entity/$Action" -Body $Data -QueryParams $Params
}

function Get-BBSapiVersions {
    <#
    .SYNOPSIS
        Returns the version history for any entity that supports it, newest first.

    .DESCRIPTION
        Most SAPI entities support /sapi/{entity}/{id}/versions, including
        mediaclip, lineitem, playout, player, and others.

    .EXAMPLE
        Get-BBSapiVersions -Entity lineitem -Id starcasino_preroll
        Get-BBSapiVersions -Entity mediaclip -Id 12345
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Entity,
        [Parameter(Mandatory)][string]$Id
    )
    # @(): PowerShell unrolls a returned list, so one version arrives as an object and none as nothing
    $result = @(Invoke-BBSapiAction -Entity $Entity -Id $Id -Action versions)
    if ($result.Count -ne 1) { return $result }

    $single = $result[0]
    if ($null -ne $single) {
        if ($single.PSObject.Properties['items'] -and $null -ne $single.items) { return $single.items }
        if ($single.PSObject.Properties['id']) { return $single }
    }
    throw "Unexpected versions response for $Entity/$Id — got: $($single | ConvertTo-Json -Depth 2)"
}

function Invoke-BBSapiRawRequest {
    <#
    .SYNOPSIS Sends an arbitrary authenticated SAPI request.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Method = 'GET',
        [hashtable]$Data   = $null,
        [hashtable]$Params = @{}
    )
    Invoke-SapiRequest -Method $Method -Path $Path -Body $Data -QueryParams $Params
}

# ---------------------------------------------------------------------------
# Analytics
# ---------------------------------------------------------------------------

function Get-BBSapiAnalyticsViews {
    <#
    .SYNOPSIS
        Aggregate view statistics with optional faceted breakdown.

    .DESCRIPTION
        Calls /sapi/analytics/views/{entityType}[/{entityId}].

        Common facets: eid, title, uid, avgViewTime, completed,
        exactPercentageViewed, lineitemInits, vastQuartiles,
        country, region, city, domain, deviceType, osName, browserName.

    .EXAMPLE
        Get-BBSapiAnalyticsViews -EntityType mediaclip -FromDate '2026-01-01' -ToDate '2026-03-31'

    .EXAMPLE
        # Per-video with facets
        $fc = @{ eid = @{limit=50} } | ConvertTo-Json -Compress
        Get-BBSapiAnalyticsViews -EntityType mediaclip -FromDate '2026-01-01' -ToDate '2026-03-31' `
            -Facets '["eid","uid"]' -FacetConfig $fc
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$EntityType,
        [Parameter(Mandatory)][string]$FromDate,
        [Parameter(Mandatory)][string]$ToDate,
        [string]$EntityId    = '',
        [string]$Facets      = '',    # JSON array string, e.g. '["eid","uid"]'
        [string]$FacetConfig = '',    # JSON object string
        [string]$Granularity = '',
        [string]$RangeFacet  = '',
        [hashtable]$ExtraParams = @{}
    )
    $path = "views/$EntityType"
    if ($EntityId) { $path += "/$EntityId" }

    $q = @{ fromDate = $FromDate; toDate = $ToDate }
    if ($Facets)      { $q['facet']       = $Facets }
    if ($FacetConfig) { $q['facetconfig'] = $FacetConfig }
    if ($Granularity) { $q['granularity'] = $Granularity }
    if ($RangeFacet)  { $q['rangefacet']  = $RangeFacet }
    foreach ($kv in $ExtraParams.GetEnumerator()) { $q[$kv.Key] = $kv.Value }

    Invoke-AnalyticsRequest -Path $path -QueryParams $q
}

function Get-BBSapiAnalyticsRange {
    <#
    .SYNOPSIS
        Time-series view counts over a date range.

    .DESCRIPTION
        Calls /sapi/analytics/range/{entityType}[/{entityId}].
        Returns an object with 'total' and 'items' (array of {datetime, total}).

        Granularity constraints: minute (<7d), hour (<30d), day (>1d),
        week (>7d), month (>30d), year (>365d).

    .EXAMPLE
        Get-BBSapiAnalyticsRange -EntityType mediaclip -FromDate '2026-01-01' -ToDate '2026-03-31' -Granularity day
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$EntityType,
        [Parameter(Mandatory)][string]$FromDate,
        [Parameter(Mandatory)][string]$ToDate,
        [string]$EntityId    = '',
        [string]$Granularity = 'day',
        [hashtable]$ExtraParams = @{}
    )
    $path = "range/$EntityType"
    if ($EntityId) { $path += "/$EntityId" }

    $q = @{ fromDate = $FromDate; toDate = $ToDate; granularity = $Granularity }
    foreach ($kv in $ExtraParams.GetEnumerator()) { $q[$kv.Key] = $kv.Value }

    Invoke-AnalyticsRequest -Path $path -QueryParams $q
}

function Get-BBSapiAnalyticsInits {
    <#
    .SYNOPSIS
        Player load (init) counts. Use with views to compute play rate.

    .EXAMPLE
        Get-BBSapiAnalyticsInits -EntityType mediaclip -FromDate '2026-01-01' -ToDate '2026-03-31'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$EntityType,
        [Parameter(Mandatory)][string]$FromDate,
        [Parameter(Mandatory)][string]$ToDate,
        [string]$EntityId    = '',
        [string]$Granularity = '',
        [hashtable]$ExtraParams = @{}
    )
    $path = "inits/$EntityType"
    if ($EntityId) { $path += "/$EntityId" }

    $q = @{ fromDate = $FromDate; toDate = $ToDate }
    if ($Granularity) { $q['granularity'] = $Granularity }
    foreach ($kv in $ExtraParams.GetEnumerator()) { $q[$kv.Key] = $kv.Value }

    Invoke-AnalyticsRequest -Path $path -QueryParams $q
}

function Get-BBSapiTopVideos {
    <#
    .SYNOPSIS Returns top N mediaclips by view count, sorted descending.

    .EXAMPLE
        Get-BBSapiTopVideos -FromDate '2026-01-01' -ToDate '2026-03-31' -Limit 20
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FromDate,
        [Parameter(Mandatory)][string]$ToDate,
        [int]$Limit = 50
    )
    $fc  = (@{ eid = @{ limit = $Limit } } | ConvertTo-Json -Compress)
    $body = Get-BBSapiAnalyticsViews -EntityType mediaclip -FromDate $FromDate -ToDate $ToDate `
                -Facets '["eid"]' -FacetConfig $fc
    $body.facets.eid | ForEach-Object { [PSCustomObject]@{ Id = $_.value; Views = $_.count } }
}

function Get-BBSapiUniqueViewers {
    <#
    .SYNOPSIS Returns unique viewer count for a period (uses uid metric:unique).

    .EXAMPLE
        Get-BBSapiUniqueViewers -EntityType mediaclip -FromDate '2026-01-01' -ToDate '2026-03-31'
        Get-BBSapiUniqueViewers -EntityType mediaclip -EntityId 12345 -FromDate '2026-01-01' -ToDate '2026-03-31'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$EntityType,
        [Parameter(Mandatory)][string]$FromDate,
        [Parameter(Mandatory)][string]$ToDate,
        [string]$EntityId = ''
    )
    $fc   = (@{ uid = @{ limit = 0; metric = 'unique' } } | ConvertTo-Json -Compress)
    $body = Get-BBSapiAnalyticsViews -EntityType $EntityType -FromDate $FromDate -ToDate $ToDate `
                -EntityId $EntityId -Facets '["uid"]' -FacetConfig $fc
    return $body.facets.unique_uid
}

function Get-BBSapiAdStats {
    <#
    .SYNOPSIS
        Per-video ad metrics: impressions (lineitemInits), per-lineitem counts,
        and VAST IAB quartile completions (25/50/75/100%).

    .DESCRIPTION
        Because the bb-backend ad-stats API silently ignores MediaClip entity
        filters (architectural gap — Redis keys are scoped to AdUnit/AdSchedule/
        LineItem only), per-video impressions must come from analytics instead.

        lineitemInits is always tracked regardless of where the creative is hosted.
        VAST quartile data requires VAST events to fire; may occasionally be
        slightly higher than lineitemInits if init events are missed.

    .EXAMPLE
        Get-BBSapiAdStats -EntityId 12345 -FromDate '2026-01-01' -ToDate '2026-03-31'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$EntityId,
        [Parameter(Mandatory)][string]$FromDate,
        [Parameter(Mandatory)][string]$ToDate
    )
    $fc = @{
        lineitemInits = @{ limit = 20 }
        vastQuartiles = @{ limit = 4 }
    } | ConvertTo-Json -Compress

    $body    = Get-BBSapiAnalyticsViews -EntityType mediaclip -EntityId $EntityId `
                   -FromDate $FromDate -ToDate $ToDate `
                   -Facets '["lineitemInits","vastQuartiles"]' -FacetConfig $fc
    $facets  = $body.facets

    $lineitems = @{}
    foreach ($item in $facets.lineitemInits) { $lineitems[$item.value] = $item.count }

    $vq = @{ '25' = 0; '50' = 0; '75' = 0; '100' = 0 }
    foreach ($item in $facets.vastQuartiles) { $vq[$item.value.ToString()] = $item.count }

    [PSCustomObject]@{
        Impressions   = ($lineitems.Values | Measure-Object -Sum).Sum
        Lineitems     = $lineitems
        VastQuartiles = $vq
    }
}

function Get-BBSapiViewcountReach {
    <#
    .SYNOPSIS
        Cumulative viewcount reach (>=X%) for a specific video.

    .DESCRIPTION
        Returns a hashtable mapping threshold → sessions that reached >= threshold%.

        Uses exactPercentageViewed = highestTo / clipDuration * 100 (the highest
        playback position reached in the session, not the exit point — seeking
        forward counts too).

        This differs from Advanced Reports, which uses [X-20, X] dropout buckets
        on the same field.

    .EXAMPLE
        Get-BBSapiViewcountReach -EntityId 12345 -FromDate '2026-01-01' -ToDate '2026-03-31'
        # Returns: @{20=1200; 40=900; 60=700; 80=400; 95=150}
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$EntityId,
        [Parameter(Mandatory)][string]$FromDate,
        [Parameter(Mandatory)][string]$ToDate,
        [int[]]$Thresholds = @(20, 40, 60, 80, 95)
    )
    $fc   = (@{ exactPercentageViewed = @{ limit = 101 } } | ConvertTo-Json -Compress)
    $body = Get-BBSapiAnalyticsViews -EntityType mediaclip -EntityId $EntityId `
                -FromDate $FromDate -ToDate $ToDate `
                -Facets '["exactPercentageViewed"]' -FacetConfig $fc

    # Build a pct → count lookup
    $dist = @{}
    foreach ($item in $body.facets.exactPercentageViewed) { $dist[[int]$item.value] = [int]$item.count }

    $result = @{}
    foreach ($t in $Thresholds) {
        $result[$t] = 0
        foreach ($kv in $dist.GetEnumerator()) {
            if ($kv.Key -ge $t) { $result[$t] += $kv.Value }
        }
    }
    return $result
}

# ---------------------------------------------------------------------------
# TUS file upload
# ---------------------------------------------------------------------------

function Send-BBSapiFile {
    <#
    .SYNOPSIS
        Upload a file via TUS protocol without creating a mediaclip entity.

    .DESCRIPTION
        Use for creatives, thumbnails, subtitle files, and images — anything
        where the entity already exists or is managed separately.

        Upload flow:
          1. POST /sapi/tus  — create upload, get presigned S3 URLs
          2. PUT <presigned>  — upload chunks directly to S3
          3. POST /sapi/tus/{id}/complete  — finalize multipart upload

    .PARAMETER FilePath
        Path to the local file.

    .PARAMETER UseType
        'commercial' (ad creative) or 'editorial' (content). Default: commercial.

    .PARAMETER MediaclipId
        Attach the uploaded file to an existing MediaClip.

    .PARAMETER OnProgress
        Optional scriptblock called with (bytesUploaded, totalBytes) after each chunk.

    .EXAMPLE
        Send-BBSapiFile -FilePath 'C:\ads\creative.mp4' -UseType commercial

    .EXAMPLE
        Send-BBSapiFile -FilePath 'C:\subs\en.srt' -MediaclipId 12345 `
            -OnProgress { param($done,$total) Write-Progress -Activity 'Uploading' -PercentComplete ($done/$total*100) }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string]$UseType      = 'commercial',
        [string]$MediaclipId  = '',
        [scriptblock]$OnProgress = $null
    )
    Assert-Connected

    $file      = Get-Item -LiteralPath $FilePath -ErrorAction Stop
    $fileSize  = $file.Length
    $fileName  = $file.Name
    $ct        = Get-ContentType $file.Extension

    $metaParts = @(
        "filename $([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($fileName)))",
        "filetype $([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($ct)))"
    )
    if ($MediaclipId) {
        $metaParts += "mediaclipId $([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($MediaclipId)))"
    }

    $tusData = Invoke-TusCreate -FileSize $fileSize -Metadata ($metaParts -join ',')
    $parts   = Invoke-S3MultipartUpload -FilePath $FilePath -S3Info $tusData.s3 -OnProgress $OnProgress
    Invoke-TusComplete -TusUploadId $tusData.tusUploadId -Parts $parts

    [PSCustomObject]@{
        TusUploadId      = $tusData.tusUploadId
        UploadIdentifier = $tusData.uploadIdentifier
        FileName         = $fileName
        FileSize         = $fileSize
        ContentType      = $ct
        S3Key            = $tusData.s3.key
        MediaclipId      = $MediaclipId
    }
}

function New-BBSapiMediaClip {
    <#
    .SYNOPSIS
        Full mediaclip creation workflow: create entity → TUS upload → S3 → complete.

    .DESCRIPTION
        Mirrors the OVP6 frontend flow:
          1. Create a mediaclip entity (to obtain a clip ID)
          2. POST /sapi/tus with mediaclipId in metadata
          3. Upload chunks to S3 via presigned URLs
          4. Complete the TUS upload

    .EXAMPLE
        New-BBSapiMediaClip -FilePath 'C:\videos\match.mp4' -Title 'Match Recap' -Status draft

    .EXAMPLE
        New-BBSapiMediaClip -FilePath 'C:\videos\ad.mp4' -UseType commercial `
            -OnProgress { param($d,$t) Write-Host "$([math]::Round($d/$t*100))%" }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string]$Title        = '',
        [string]$Description  = '',
        [string[]]$Tags       = @(),
        [string]$UseType      = 'editorial',
        [string]$Status       = 'draft',
        [hashtable]$ExtraFields = @{},
        [scriptblock]$OnProgress = $null
    )
    Assert-Connected

    $file      = Get-Item -LiteralPath $FilePath -ErrorAction Stop
    $fileSize  = $file.Length
    $fileName  = $file.Name
    $fileBase  = [System.IO.Path]::GetFileNameWithoutExtension($fileName)
    $ct        = Get-ContentType $file.Extension
    $mediaType = if ($ct -like 'video/*') { 'video' } else { 'audio' }

    # Step 1 — create the mediaclip entity
    $clipData = @{
        title            = if ($Title) { $Title } else { $fileBase }
        originalfilename = $fileName
        mediatype        = $mediaType
        usetype          = $UseType
        status           = $Status
    }
    if ($Description) { $clipData['description'] = $Description }
    if ($Tags.Count)  { $clipData['tags']         = $Tags }
    foreach ($kv in $ExtraFields.GetEnumerator()) { $clipData[$kv.Key] = $kv.Value }

    $clip   = New-BBSapiEntity -Entity mediaclip -Data $clipData
    $clipId = if ($clip.id) { "$($clip.id)" } elseif ($clip.mediaclipId) { "$($clip.mediaclipId)" } else { $null }
    if (-not $clipId) {
        throw "Failed to obtain mediaclip ID from create response. Keys: $($clip.PSObject.Properties.Name -join ', ')"
    }

    # Step 2 — TUS create with mediaclipId in metadata
    $metaParts = @(
        "filename $([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($fileName)))",
        "filetype $([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($ct)))",
        "mediaclipId $([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($clipId)))"
    )
    $tusData = Invoke-TusCreate -FileSize $fileSize -Metadata ($metaParts -join ',')

    # Step 3 — upload to S3
    $parts   = Invoke-S3MultipartUpload -FilePath $FilePath -S3Info $tusData.s3 -OnProgress $OnProgress

    # Step 4 — complete
    Invoke-TusComplete -TusUploadId $tusData.tusUploadId -Parts $parts

    [PSCustomObject]@{
        MediaclipId      = $clipId
        TusUploadId      = $tusData.tusUploadId
        UploadIdentifier = $tusData.uploadIdentifier
        FileName         = $fileName
        FileSize         = $fileSize
        ContentType      = $ct
        S3Key            = $tusData.s3.key
    }
}

# -- TUS internal helpers --

function Invoke-TusCreate {
    param([long]$FileSize, [string]$Metadata)
    Assert-Connected
    $headers = Get-AuthHeaders
    $headers['Tus-Resumable']   = '1.0.0'
    $headers['Upload-Length']   = "$FileSize"
    $headers['Upload-Metadata'] = $Metadata

    try {
        $resp = Invoke-RestMethod -Method POST `
            -Uri "$($script:Session.BaseUrl)/sapi/tus" `
            -Headers $headers -ErrorAction Stop
    }
    catch [Microsoft.PowerShell.Commands.HttpResponseException] {
        throw "TUS create failed: $($_.Exception.Message)"
    }

    # Normalise wrapped response
    if ($resp.PSObject.Properties['tusUploadId']) { return $resp }
    if ($resp.PSObject.Properties['data'])        { return $resp.data }
    throw "Unexpected TUS create response — keys: $($resp.PSObject.Properties.Name -join ', ')"
}

function Invoke-TusComplete {
    param([string]$TusUploadId, [array]$Parts)
    Assert-Connected
    $headers = Get-AuthHeaders
    $headers['Tus-Resumable'] = '1.0.0'
    $headers['Content-Type']  = 'application/json'

    try {
        Invoke-RestMethod -Method POST `
            -Uri "$($script:Session.BaseUrl)/sapi/tus/$TusUploadId/complete" `
            -Headers $headers -Body ($Parts | ConvertTo-Json -Compress) -ErrorAction Stop
    }
    catch [Microsoft.PowerShell.Commands.HttpResponseException] {
        throw "TUS complete failed: $($_.Exception.Message)"
    }
}

function Invoke-S3MultipartUpload {
    param([string]$FilePath, [object]$S3Info, [scriptblock]$OnProgress)

    $fileBytes    = [System.IO.File]::ReadAllBytes($FilePath)
    $fileSize     = $fileBytes.Length
    $partSize     = if ($S3Info.partSize) { [int]$S3Info.partSize } else { 5 * 1024 * 1024 }
    $parts        = [System.Collections.Generic.List[hashtable]]::new()
    $bytesUploaded = 0

    foreach ($entry in $S3Info.presignedUrls) {
        $partNumber = [int]$entry.partNumber
        $url        = $entry.url
        $start      = ($partNumber - 1) * $partSize
        $end        = [Math]::Min($start + $partSize, $fileSize)
        $chunk      = $fileBytes[$start..($end - 1)]

        $resp = Invoke-WebRequest -Method PUT -Uri $url -Body $chunk `
            -ContentType 'application/octet-stream' -ErrorAction Stop

        if ($resp.StatusCode -lt 200 -or $resp.StatusCode -ge 300) {
            throw "S3 upload failed for part $partNumber`: HTTP $($resp.StatusCode)"
        }

        $etag = ($resp.Headers['ETag'] -replace '"', '').Trim()
        $parts.Add(@{ PartNumber = $partNumber; ETag = $etag })

        $bytesUploaded += $chunk.Length
        if ($OnProgress) { & $OnProgress $bytesUploaded $fileSize }
    }
    return $parts.ToArray()
}

function Get-ContentType {
    param([string]$Extension)
    $map = @{
        '.mp4'  = 'video/mp4'; '.mov' = 'video/quicktime'
        '.avi'  = 'video/x-msvideo'; '.mkv' = 'video/x-matroska'
        '.webm' = 'video/webm'; '.mp3' = 'audio/mpeg'
        '.aac'  = 'audio/aac'; '.wav'  = 'audio/wav'
        '.jpg'  = 'image/jpeg'; '.jpeg' = 'image/jpeg'
        '.png'  = 'image/png'; '.gif'   = 'image/gif'
        '.webp' = 'image/webp'; '.srt'  = 'application/x-subrip'
        '.vtt'  = 'text/vtt'; '.pdf'    = 'application/pdf'
    }
    return $map[$Extension.ToLower()] ?? 'application/octet-stream'
}

# ---------------------------------------------------------------------------
# Module exports
# ---------------------------------------------------------------------------

Export-ModuleMember -Function @(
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
