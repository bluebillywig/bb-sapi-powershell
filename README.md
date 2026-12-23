# BBSapi PowerShell Module

PowerShell module for the [Blue Billywig](https://www.bluebillywig.com/) Streaming API (SAPI).

Requires **PowerShell 7+** (cross-platform: Windows, macOS, Linux).

## Features

- HOTP authentication (HMAC-SHA1, 120-second window) — same scheme as the PHP and Python SDKs
- Generic entity CRUD: `Get-BBSapiEntity`, `New-BBSapiEntity`, `Set-BBSapiEntity`, `Remove-BBSapiEntity`
- Version history for any entity via `Get-BBSapiVersions`
- Full analytics API with convenience helpers
- TUS file upload: `Send-BBSapiFile` and `New-BBSapiMediaClip`
- Follows PowerShell conventions: approved verbs, `-WhatIf` support, `Write-Progress`-friendly

## Installation

### From PowerShell Gallery (recommended)

```powershell
Install-Module -Name BBSapi -Scope CurrentUser
```

### From source

```powershell
git clone https://github.com/bluebillywig/bb-sapi-powershell.git
Import-Module ./bb-sapi-powershell/BBSapi/BBSapi.psd1
```

## Quick start

```powershell
# Connect
Connect-BBSapi -BaseUrl 'https://mypub.bbvms.com' -SharedSecret '123-abc123def...'

# Fetch a mediaclip
Get-BBSapiEntity -Entity mediaclip -Id 12345

# List published clips
Get-BBSapiEntityList -Entity mediaclip -Sort 'createddate DESC' -Filters @{status='published'}

# Top 10 videos this quarter
Get-BBSapiTopVideos -FromDate '2026-01-01' -ToDate '2026-03-31' -Limit 10

# Upload a video file
New-BBSapiMediaClip -FilePath 'C:\videos\match.mp4' -Title 'Match Recap' `
    -OnProgress { param($done, $total)
        Write-Progress -Activity 'Uploading' -PercentComplete ($done / $total * 100) }
```

## Authentication

The SAPI uses HOTP (HMAC-SHA1) with a 120-second time window.

Obtain your shared secret from: **Account Settings → API Keys → Show Secret**

Format: `{id}-{hex_secret}` — e.g. `123-0123456789abcdef0123456789abcdef`

```powershell
# Store securely using SecretManagement (recommended)
Install-Module Microsoft.PowerShell.SecretManagement
Set-Secret -Name BBSapiSecret -Secret '123-012...'

Connect-BBSapi -BaseUrl 'https://mypub.bbvms.com' `
               -SharedSecret (Get-Secret -Name BBSapiSecret -AsPlainText)
```

Never hard-code credentials in scripts. Use environment variables or `SecretManagement`.

## Entity operations

```powershell
# Fetch single entity
Get-BBSapiEntity -Entity mediaclip -Id 12345

# List with filters
Get-BBSapiEntityList -Entity mediaclip -Limit 20 -Sort 'createddate DESC' `
    -Filters @{ status = 'published' }

# Search (Solr query syntax)
Search-BBSapi -Query 'title:football' -EntityType MediaClip -Limit 10

# Create
New-BBSapiEntity -Entity mediaclip -Data @{ title = 'New Video'; status = 'draft' }

# Update
Set-BBSapiEntity -Entity mediaclip -Id 12345 -Data @{ title = 'Updated Title' }

# Delete (soft)
Remove-BBSapiEntity -Entity mediaclip -Id 12345

# Delete (permanent) — supports -WhatIf
Remove-BBSapiEntity -Entity mediaclip -Id 12345 -Purge

# Entity action
Invoke-BBSapiAction -Entity mediaclip -Id 12345 -Action publish -Method PUT

# Version history (works for any entity: mediaclip, lineitem, playout, player, ...)
Get-BBSapiVersions -Entity lineitem -Id starcasino_preroll
Get-BBSapiVersions -Entity mediaclip -Id 12345
```

### Updating a playlist or channel

```powershell
Set-BBSapiEntity -Entity playlist -Id 12 -Data @{
    title    = 'Updated Title'
    status   = 'published'   # see the warning below
    listtype = 'static'
    items    = @(@{ id = '123'; type = 'MediaClip' })
    cat      = @('news')
}
```

**Warning:** SAPI does not keep every field that an update leaves out. Send these with every update:

- Playlists: `listtype`, with the current type of the playlist (`static`, `dynamic` or `collection`).
  Without it SAPI makes the playlist static, and a dynamic playlist or a collection loses its contents.
- Static playlists and collections: `items`. Without it the playlist loses all its items. The `items`
  of a `Get-BBSapiEntity` leave out projects, so add those yourself.
- Dynamic playlists: `filterType` with its `filters` or `query`. Without them SAPI replaces the query.
- Playlists: `cat` (a list of tag names). Without it the playlist loses its tags.
- Playlists: `usetype`. Without it the use type becomes `editorial`.
- Playlists and channels: `status`. Without it a published playlist or channel becomes a draft.

`Set-BBSapiEntity -Entity playlist` always sends the id in the body too (an `id` in the properties is replaced), because SAPI
creates a new playlist when the body has none.
It does the same for the other names of a playlist (`mediacliplist`, `cliplist` and `preset`); other
entities are sent as given.

## Analytics

```powershell
# Aggregate views with facets
$fc = @{ eid = @{limit=50}; uid = @{limit=0; metric='unique'} } | ConvertTo-Json -Compress
Get-BBSapiAnalyticsViews -EntityType mediaclip `
    -FromDate '2026-01-01' -ToDate '2026-03-31' `
    -Facets '["eid","uid"]' -FacetConfig $fc

# Time-series (day by day)
Get-BBSapiAnalyticsRange -EntityType mediaclip `
    -FromDate '2026-01-01' -ToDate '2026-03-31' -Granularity day

# Player init counts (use with views for play rate)
Get-BBSapiAnalyticsInits -EntityType mediaclip -FromDate '2026-01-01' -ToDate '2026-03-31'

# Top N videos
Get-BBSapiTopVideos -FromDate '2026-01-01' -ToDate '2026-03-31' -Limit 20

# Unique viewers
Get-BBSapiUniqueViewers -EntityType mediaclip -FromDate '2026-01-01' -ToDate '2026-03-31'
Get-BBSapiUniqueViewers -EntityType mediaclip -EntityId 12345 -FromDate '2026-01-01' -ToDate '2026-03-31'

# Per-video ad stats (impressions + VAST quartiles)
$ad = Get-BBSapiAdStats -EntityId 12345 -FromDate '2026-01-01' -ToDate '2026-03-31'
$ad.Impressions          # total lineitemInits (ad impression proxy)
$ad.VastQuartiles['50']  # sessions where VAST 50% quartile fired
$ad.Lineitems            # hashtable: lineitem name → count

# Viewcount reach (cumulative ≥X%)
$reach = Get-BBSapiViewcountReach -EntityId 12345 -FromDate '2026-01-01' -ToDate '2026-03-31'
$reach[60]  # sessions that reached ≥60% of the video
```

### Analytics notes

**Per-video impressions** — use `lineitemInits` from the analytics API, not the ad-stats API.
The bb-backend ad-stats API silently ignores `MediaClip` entity filters (Redis keys are
scoped to AdUnit/AdSchedule/LineItem only — architectural gap, not a bug).

**`exactPercentageViewed`** = `highestTo / clipDuration × 100` — the highest playback
position reached, not the exit point. A viewer who skips to 80% counts as reaching 80%.

**VAST quartile counts** may occasionally exceed `lineitemInits` — they come from
different event streams (a VAST progress event can arrive without a corresponding init event).

## File uploads (TUS)

```powershell
# Upload a creative (no mediaclip entity created)
$result = Send-BBSapiFile -FilePath 'C:\ads\creative.mp4' -UseType commercial
$result.TusUploadId

# Attach a subtitle to an existing mediaclip
Send-BBSapiFile -FilePath 'C:\subs\en.srt' -MediaclipId 12345

# Full mediaclip creation workflow
$result = New-BBSapiMediaClip `
    -FilePath    'C:\videos\match.mp4' `
    -Title       'Match Recap' `
    -Description 'Highlights from the quarter-final' `
    -Tags        @('football', 'highlights') `
    -Status      draft `
    -OnProgress  { param($done, $total)
        Write-Progress -Activity 'Uploading' -Status "$([math]::Round($done/1MB,1)) MB / $([math]::Round($total/1MB,1)) MB" `
                       -PercentComplete ($done / $total * 100) }

$result.MediaclipId  # e.g. "12345"
```

### TUS upload flow

```
POST /sapi/tus                    ← create upload, get presigned S3 URLs
  Upload-Metadata: filename <b64>, filetype <b64> [, mediaclipId <b64>]

PUT  <presigned_url>  (×N parts)  ← chunks uploaded directly to S3
  ← collect ETag from each response

POST /sapi/tus/{id}/complete      ← finalize multipart upload
  [{PartNumber, ETag}, ...]
```

## Examples

See [`examples/analytics_export.ps1`](examples/analytics_export.ps1) for a script that
exports top N videos with ad metrics and viewcount reach to a CSV file.

```powershell
$env:SAPI_BASE_URL      = 'https://mypub.bbvms.com'
$env:SAPI_SHARED_SECRET = '123-...'
.\examples\analytics_export.ps1 -FromDate '2026-01-01' -ToDate '2026-03-31' -TopN 50
```

## Testing

Requires [Pester](https://pester.dev/) v5+:

```powershell
Install-Module -Name Pester -MinimumVersion 5.0 -Force
Invoke-Pester tests/BBSapi.Tests.ps1 -Output Detailed
```

## Publishing to PowerShell Gallery

```powershell
# One-time: register API key from powershellgallery.com → Account → API Keys
$apiKey = 'your-psget-api-key'

# Publish
Publish-Module -Path ./BBSapi -NuGetApiKey $apiKey -Repository PSGallery
```

After publishing, anyone can install with:

```powershell
Install-Module -Name BBSapi -Scope CurrentUser
```

## License

MIT
