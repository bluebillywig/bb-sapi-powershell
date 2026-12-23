<#
.SYNOPSIS
    Analytics export example — top videos with ad stats as a CSV.

.DESCRIPTION
    Exports top N content videos with views, VAST quartile data, viewcount reach,
    and ad impressions to a CSV file.

.EXAMPLE
    $env:SAPI_BASE_URL     = 'https://mypub.bbvms.com'
    $env:SAPI_SHARED_SECRET = '123-yoursecret'
    .\analytics_export.ps1

.EXAMPLE
    .\analytics_export.ps1 -FromDate '2026-01-01' -ToDate '2026-03-31' -TopN 20 -OutFile report.csv
#>
[CmdletBinding()]
param(
    [string]$BaseUrl      = $env:SAPI_BASE_URL,
    [string]$SharedSecret = $env:SAPI_SHARED_SECRET,
    [string]$FromDate     = '2026-01-01',
    [string]$ToDate       = '2026-03-31',
    [int]$TopN            = 50,
    [string]$OutFile      = "analytics_$($FromDate)_$($ToDate).csv"
)

Import-Module (Join-Path $PSScriptRoot '../BBSapi/BBSapi.psd1') -Force

if (-not $BaseUrl -or -not $SharedSecret) {
    Write-Error 'Set SAPI_BASE_URL and SAPI_SHARED_SECRET environment variables.'
    exit 1
}

Connect-BBSapi -BaseUrl $BaseUrl -SharedSecret $SharedSecret

Write-Host "Fetching top $TopN videos ($FromDate – $ToDate)…"
$topVideos = Get-BBSapiTopVideos -FromDate $FromDate -ToDate $ToDate -Limit $TopN

# Enrich with metadata to filter out ad creatives (usetype: commercial)
$ids   = $topVideos.Id -join ' OR '
$meta  = @{}
(Search-BBSapi -Query "id:($ids)" -EntityType MediaClip -Fields 'id,title,usetype' -Limit $TopN).items |
    ForEach-Object { $meta[$_.id.ToString()] = $_ }

$content = $topVideos | Where-Object {
    $m = $meta[$_.Id.ToString()]
    if (-not $m) { Write-Warning "Video $($_.Id) not in metadata; skipping."; return $false }
    $m.usetype -ne 'commercial'
}

Write-Host "Found $($content.Count) content videos."

$rows = foreach ($v in $content) {
    $vid = $v.Id.ToString()
    Write-Host "  Processing $vid ($($meta[$vid].title))…"

    $ad    = Get-BBSapiAdStats       -EntityId $vid -FromDate $FromDate -ToDate $ToDate
    $reach = Get-BBSapiViewcountReach -EntityId $vid -FromDate $FromDate -ToDate $ToDate

    [PSCustomObject]@{
        Id           = $vid
        Title        = $meta[$vid].title
        Views        = $v.Views
        Impressions  = $ad.Impressions
        VAST_25      = $ad.VastQuartiles['25']
        VAST_50      = $ad.VastQuartiles['50']
        VAST_75      = $ad.VastQuartiles['75']
        VAST_100     = $ad.VastQuartiles['100']
        Reach_20pct  = $reach[20]
        Reach_40pct  = $reach[40]
        Reach_60pct  = $reach[60]
        Reach_80pct  = $reach[80]
        Reach_95pct  = $reach[95]
    }
}

$rows | Export-Csv -Path $OutFile -NoTypeInformation -Encoding UTF8
Write-Host "Saved: $OutFile ($($rows.Count) rows)"
