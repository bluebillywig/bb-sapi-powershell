#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
<#
.SYNOPSIS Pester tests for the BBSapi module.
#>

# At discovery, because InModuleScope needs the module there; it stays loaded for the run.
BeforeDiscovery {
    Import-Module (Join-Path $PSScriptRoot '../BBSapi/BBSapi.psd1') -Force
}

Describe 'HOTP token generation' {
    InModuleScope BBSapi {
        It 'produces a token in {id}-{hex} format' {
            $token = Get-HotpToken -SharedSecret '123-deadbeef' -Timestamp 0
            $token | Should -Match '^123-[0-9a-f]{40}$'
        }

        It 'is deterministic for the same timestamp' {
            $t1 = Get-HotpToken -SharedSecret '123-deadbeef' -Timestamp 100
            $t2 = Get-HotpToken -SharedSecret '123-deadbeef' -Timestamp 100
            $t1 | Should -Be $t2
        }

        It 'changes at a 120-second window boundary' {
            $t1 = Get-HotpToken -SharedSecret '123-deadbeef' -Timestamp 119
            $t2 = Get-HotpToken -SharedSecret '123-deadbeef' -Timestamp 120
            $t1 | Should -Not -Be $t2
        }

        It 'matches the reference implementation' {
            # HMAC-SHA1 of counter 14166666 (1700000000 / 120, rounded down), computed with Python
            $expected = '123-3447cccdc4cf2f07f6b1f9e4c7848c7892d4e3f3'

            $actual = Get-HotpToken -SharedSecret '123-deadbeef' -Timestamp 1700000000
            $actual | Should -Be $expected
        }
    }
}

Describe 'Connect-BBSapi' {
    It 'sets session state' {
        Connect-BBSapi -BaseUrl 'https://test.bbvms.com' -SharedSecret '1-abc'
        InModuleScope BBSapi { $script:Session | Should -Not -BeNullOrEmpty }
    }

    It 'trims trailing slash from BaseUrl' {
        Connect-BBSapi -BaseUrl 'https://test.bbvms.com/' -SharedSecret '1-abc'
        InModuleScope BBSapi { $script:Session.BaseUrl | Should -Be 'https://test.bbvms.com' }
    }

    It 'throws for SharedSecret without dash' {
        { Connect-BBSapi -BaseUrl 'https://x.bbvms.com' -SharedSecret 'nodash' } |
            Should -Throw
    }
}

Describe 'Disconnect-BBSapi' {
    It 'clears session state' {
        Connect-BBSapi -BaseUrl 'https://test.bbvms.com' -SharedSecret '1-abc'
        Disconnect-BBSapi
        InModuleScope BBSapi { $script:Session | Should -BeNullOrEmpty }
    }
}

Describe 'Assert-Connected' {
    BeforeEach { Disconnect-BBSapi }

    It 'throws when not connected' {
        { InModuleScope BBSapi { Assert-Connected } } | Should -Throw 'Not connected*'
    }
}

Describe 'Get-BBSapiViewcountReach' {
    It 'computes cumulative reach correctly' {
        # Mock the analytics API response
        Mock -ModuleName BBSapi Invoke-AnalyticsRequest {
            [PSCustomObject]@{
                facets = [PSCustomObject]@{
                    exactPercentageViewed = @(
                        [PSCustomObject]@{ value = 10; count = 5 }
                        [PSCustomObject]@{ value = 40; count = 10 }
                        [PSCustomObject]@{ value = 80; count = 3 }
                    )
                }
            }
        }
        Connect-BBSapi -BaseUrl 'https://test.bbvms.com' -SharedSecret '1-abc'

        $reach = Get-BBSapiViewcountReach -EntityId '1' -FromDate '2026-01-01' -ToDate '2026-03-31' `
                     -Thresholds @(20, 80)

        # >=20%: count(40)+count(80) = 13
        $reach[20] | Should -Be 13
        # >=80%: count(80) = 3
        $reach[80] | Should -Be 3
    }

    It 'returns 0 for thresholds with no matching data' {
        Mock -ModuleName BBSapi Invoke-AnalyticsRequest {
            [PSCustomObject]@{ facets = [PSCustomObject]@{ exactPercentageViewed = @() } }
        }
        Connect-BBSapi -BaseUrl 'https://test.bbvms.com' -SharedSecret '1-abc'
        $reach = Get-BBSapiViewcountReach -EntityId '1' -FromDate '2026-01-01' -ToDate '2026-03-31'
        $reach[95] | Should -Be 0
    }
}

Describe 'Get-ContentType' {
    InModuleScope BBSapi {
        It 'returns correct MIME type for known extensions' {
            Get-ContentType '.mp4'  | Should -Be 'video/mp4'
            Get-ContentType '.srt'  | Should -Be 'application/x-subrip'
            Get-ContentType '.jpg'  | Should -Be 'image/jpeg'
        }

        It 'falls back to application/octet-stream for unknown extensions' {
            Get-ContentType '.xyz' | Should -Be 'application/octet-stream'
        }

        It 'is case-insensitive' {
            Get-ContentType '.MP4' | Should -Be 'video/mp4'
        }
    }
}

Describe 'Get-BBSapiVersions response shape handling' {
    BeforeEach { Connect-BBSapi -BaseUrl 'https://test.bbvms.com' -SharedSecret '1-abc' }

    It 'returns array directly when API returns a bare list' {
        Mock -ModuleName BBSapi Invoke-BBSapiAction { return @(
            @{ id = 'v1'; date = '2026-01-01'; isLatest = $false }
            @{ id = 'v2'; date = '2026-02-01'; isLatest = $true }
        )}
        $result = Get-BBSapiVersions -Entity lineitem -Id 'my-lineitem'
        $result.Count | Should -Be 2
    }

    It 'returns the versions of a bare list with <Count> version(s)' -ForEach @(
        @{ Count = 0; Json = '[]' }
        @{ Count = 1; Json = '[{"id":"v1","date":"2026-01-01","isLatest":true}]' }
    ) {
        Mock -ModuleName BBSapi Invoke-RestMethod { ConvertFrom-Json $Json -NoEnumerate }.GetNewClosure()
        $result = @(Get-BBSapiVersions -Entity lineitem -Id 'my-lineitem')
        $result.Count | Should -Be $Count
        if ($Count) { $result[0].id | Should -Be 'v1' }
    }

    It 'extracts items from {items:[]} envelope' {
        Mock -ModuleName BBSapi Invoke-BBSapiAction {
            return [PSCustomObject]@{ items = @(@{ id = 'v1' }) }
        }
        $result = Get-BBSapiVersions -Entity lineitem -Id 'my-lineitem'
        $result.Count | Should -Be 1
    }

    It 'throws on unexpected response shape' {
        Mock -ModuleName BBSapi Invoke-BBSapiAction {
            return [PSCustomObject]@{ something = 'unexpected' }
        }
        { Get-BBSapiVersions -Entity lineitem -Id 'x' } | Should -Throw 'Unexpected versions response*'
    }
}

Describe 'Set-BBSapiEntity' {
    BeforeEach {
        Connect-BBSapi -BaseUrl 'https://test.bbvms.com' -SharedSecret '1-abc'
        Mock -ModuleName BBSapi Invoke-RestMethod { }
    }

    It 'sends the id argument in the body of a <Entity> update' -ForEach @(
        @{ Entity = 'playlist' }, @{ Entity = 'mediacliplist' }, @{ Entity = 'cliplist' }, @{ Entity = 'preset' }
    ) {
        $data = @{ title = 'New' }
        Set-BBSapiEntity -Entity $Entity -Id 12 -Data $data
        Should -Invoke -ModuleName BBSapi Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $sent = $Body | ConvertFrom-Json -AsHashtable
            $Method -eq 'PUT' -and $Uri -eq "https://test.bbvms.com/sapi/$Entity/12" -and
                $sent.Count -eq 2 -and $sent['id'] -ceq '12' -and $sent['title'] -ceq 'New'
        }
        $data.Count | Should -Be 1
    }

    It 'replaces an id in the data, whatever its case, without changing the data' {
        $data = @{ Id = '999'; title = 'New' }
        Set-BBSapiEntity -Entity playlist -Id 12 -Data $data
        Should -Invoke -ModuleName BBSapi Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Body -cmatch '"id":"12"' -and $Body -notmatch '999'
        }
        $data['Id'] | Should -Be '999'
    }

    It 'sends the data of another entity as given' {
        Set-BBSapiEntity -Entity mediaclip -Id 12 -Data @{ title = 'New' }
        Should -Invoke -ModuleName BBSapi Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Body -ceq '{"title":"New"}'
        }
    }
}
