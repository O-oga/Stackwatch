#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$AsLibrary,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Arguments
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$script:SrcDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:AppDir = Split-Path -Parent $script:SrcDir
$script:ConfigDir = Join-Path $script:AppDir 'config'
$script:SecretsDir = Join-Path $script:AppDir 'secrets'
$script:LogsDir = Join-Path $script:AppDir 'logs'
$script:LegacyDataDir = Join-Path $script:AppDir 'data'
$script:SettingsPath = Join-Path $script:ConfigDir 'settings.json'
$script:StacksPath = Join-Path $script:ConfigDir 'stacks.json'
$script:TokenPath = Join-Path $script:SecretsDir 'token'
$script:UiConfigPath = Join-Path $script:ConfigDir 'ui.json'
$script:LogPath = Join-Path $script:LogsDir 'stackwatch.log'
$script:PortainerUrl = ''
$script:ApiHeaders = @{}
$script:Http = $null
$script:RegistryTokens = @{}
$script:RegistryDigests = @{}
$script:ConsoleOutput = -not $AsLibrary
$script:ProgressCallback = $null
$script:WantedStacks = @()
$script:IgnoreImages = @()
$script:ExcludeServicesByStack = @{}

function Write-Log {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO'
    )

    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    $logDir = Split-Path -Parent $script:LogPath
    if (-not (Test-Path -LiteralPath $logDir)) {
        New-Item -ItemType Directory -Path $logDir | Out-Null
    }
    Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8

    if (-not $script:ConsoleOutput) {
        return
    }

    switch ($Level) {
        'WARN' { Write-Host $Message -ForegroundColor Yellow }
        'ERROR' { Write-Host $Message -ForegroundColor Red }
        default { Write-Host $Message }
    }
}

function Send-StackProgress {
    param(
        [Parameter(Mandatory = $true)][string]$Type,
        [string]$Message = '',
        [int]$Current = 0,
        [int]$Total = 0,
        [double]$Percent = -1,
        $Report
    )

    if ($null -eq $script:ProgressCallback) {
        return
    }

    $event = [pscustomobject]@{
        Type    = $Type
        Message = $Message
        Current = $Current
        Total   = $Total
        Percent = $Percent
        Report  = $Report
    }
    & $script:ProgressCallback $event
}

function Get-JsonFile {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Не найден файл: $Path"
    }

    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "Файл пустой: $Path"
    }

    return $raw | ConvertFrom-Json
}

function Save-JsonFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Value
    )

    $json = ConvertTo-Json -InputObject $Value -Depth 8
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($Path, $json + [Environment]::NewLine, $utf8)
}

function Get-ApiToken {
    if (-not (Test-Path -LiteralPath $script:TokenPath)) {
        throw 'Нет файла с токеном. Откройте Start-Stackwatch.bat и завершите первоначальную настройку.'
    }

    $token = (Get-Content -LiteralPath $script:TokenPath -Raw -Encoding UTF8).Trim()
    if ([string]::IsNullOrWhiteSpace($token)) {
        throw 'Файл токена пустой. Откройте Start-Stackwatch.bat и укажите API-токен Portainer.'
    }

    return $token
}

function Save-ApiToken {
    param([Parameter(Mandatory = $true)][string]$Token)

    $value = $Token.Trim()
    if ([string]::IsNullOrWhiteSpace($value)) {
        throw 'API-токен пустой.'
    }

    $utf8 = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($script:TokenPath, $value, $utf8)
}

function Get-LegacyConfigPath {
    return Join-Path $script:AppDir 'update_all_stacks.config.json'
}

function Ensure-Directory {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path | Out-Null
    }
}

function Move-IfMissing {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination
    )

    if ((Test-Path -LiteralPath $Destination) -or -not (Test-Path -LiteralPath $Source)) {
        return
    }

    $destinationDir = Split-Path -Parent $Destination
    Ensure-Directory -Path $destinationDir
    Move-Item -LiteralPath $Source -Destination $Destination
}

function Initialize-StackwatchStorage {
    Ensure-Directory -Path $script:ConfigDir
    Ensure-Directory -Path $script:SecretsDir
    Ensure-Directory -Path $script:LogsDir

    Move-IfMissing -Source (Join-Path $script:LegacyDataDir 'settings.json') -Destination $script:SettingsPath
    Move-IfMissing -Source (Join-Path $script:LegacyDataDir 'stacks.json') -Destination $script:StacksPath
    Move-IfMissing -Source (Join-Path $script:LegacyDataDir 'ui.json') -Destination $script:UiConfigPath
    Move-IfMissing -Source (Join-Path $script:LegacyDataDir 'token') -Destination $script:TokenPath
    Move-IfMissing -Source (Join-Path $script:LegacyDataDir 'stackwatch.log') -Destination $script:LogPath

    $legacyConfigPath = Get-LegacyConfigPath
    $legacyTokenPath = Join-Path $script:AppDir 'update_all_stacks.token'
    $legacyLogPath = Join-Path $script:AppDir 'update_all_stacks.log'

    if ((-not (Test-Path -LiteralPath $script:SettingsPath) -or -not (Test-Path -LiteralPath $script:StacksPath)) -and (Test-Path -LiteralPath $legacyConfigPath)) {
        $legacy = Get-JsonFile -Path $legacyConfigPath
        if (-not (Test-Path -LiteralPath $script:SettingsPath)) {
            $ignore = @()
            if ($legacy.PSObject.Properties['ignoreImages'] -and $legacy.ignoreImages) {
                $ignore = @($legacy.ignoreImages)
            }
            Save-JsonFile -Path $script:SettingsPath -Value @{
                portainerUrl = [string]$legacy.portainerUrl
                ignoreImages = $ignore
            }
        }
        if (-not (Test-Path -LiteralPath $script:StacksPath)) {
            $items = @()
            foreach ($name in @($legacy.stacks)) {
                if ([string]::IsNullOrWhiteSpace([string]$name)) { continue }
                $items += @{
                    name            = [string]$name
                    excludeServices = @()
                }
            }
            Save-JsonFile -Path $script:StacksPath -Value @{ stacks = $items }
        }
    }

    if (-not (Test-Path -LiteralPath $script:TokenPath) -and (Test-Path -LiteralPath $legacyTokenPath)) {
        Copy-Item -LiteralPath $legacyTokenPath -Destination $script:TokenPath -Force
    }

    if (-not (Test-Path -LiteralPath $script:UiConfigPath)) {
        Save-JsonFile -Path $script:UiConfigPath -Value @{
            theme               = 'system'
            language            = 'en'
            statusPanelVisible  = $true
        }
    }

    if (-not (Test-Path -LiteralPath $script:LogPath) -and (Test-Path -LiteralPath $legacyLogPath)) {
        Copy-Item -LiteralPath $legacyLogPath -Destination $script:LogPath -Force
    }

    if (-not (Test-Path -LiteralPath $script:SettingsPath)) {
        Save-JsonFile -Path $script:SettingsPath -Value @{
            portainerUrl = ''
            ignoreImages = @()
        }
    }
    if (-not (Test-Path -LiteralPath $script:StacksPath)) {
        Save-JsonFile -Path $script:StacksPath -Value @{ stacks = @() }
    }
    if (-not (Test-Path -LiteralPath $script:TokenPath)) {
        $utf8 = New-Object System.Text.UTF8Encoding $false
        [System.IO.File]::WriteAllText($script:TokenPath, '', $utf8)
    }
}

function Get-StackwatchSettings {
    Initialize-StackwatchStorage
    return Get-JsonFile -Path $script:SettingsPath
}

function Save-StackwatchSettings {
    param(
        [Parameter(Mandatory = $true)][string]$PortainerUrl,
        [string[]]$IgnoreImages
    )

    $url = $PortainerUrl.Trim().TrimEnd('/')
    if ([string]::IsNullOrWhiteSpace($url)) {
        throw 'URL Portainer пустой.'
    }

    $ignore = @()
    if ($IgnoreImages) {
        $ignore = @($IgnoreImages)
    }
    elseif (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $current = Get-JsonFile -Path $script:SettingsPath
            if ($current.PSObject.Properties['ignoreImages'] -and $current.ignoreImages) {
                $ignore = @($current.ignoreImages)
            }
        }
        catch { }
    }

    Save-JsonFile -Path $script:SettingsPath -Value @{
        portainerUrl = $url
        ignoreImages = $ignore
    }
}

function Get-WatchedStackEntries {
    Initialize-StackwatchStorage
    $config = Get-JsonFile -Path $script:StacksPath
    $entries = New-Object System.Collections.Generic.List[object]
    foreach ($item in @(ConvertTo-ItemArray $config.stacks)) {
        if ($null -eq $item) { continue }
        $name = ''
        $exclude = @()
        $id = 0
        if ($item -is [string]) {
            $name = [string]$item
        }
        else {
            if ($item.PSObject.Properties['name']) { $name = [string]$item.name }
            if ($item.PSObject.Properties['excludeServices'] -and $item.excludeServices) {
                $exclude = @($item.excludeServices | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
            }
            if ($item.PSObject.Properties['id'] -and $item.id) {
                $id = [int]$item.id
            }
        }
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $entries.Add([pscustomobject]@{
                Name            = $name
                Id              = $id
                ExcludeServices = $exclude
            })
    }
    return $entries.ToArray()
}

function Save-WatchedStackEntries {
    param([Parameter(Mandatory = $true)][object[]]$Entries)

    $items = @()
    foreach ($entry in @($Entries)) {
        $name = [string]$entry.Name
        if ([string]::IsNullOrWhiteSpace($name) -and $entry.PSObject.Properties['name']) {
            $name = [string]$entry.name
        }
        if ([string]::IsNullOrWhiteSpace($name)) { continue }

        $exclude = @()
        if ($entry.PSObject.Properties['ExcludeServices'] -and $entry.ExcludeServices) {
            $exclude = @($entry.ExcludeServices)
        }
        elseif ($entry.PSObject.Properties['excludeServices'] -and $entry.excludeServices) {
            $exclude = @($entry.excludeServices)
        }

        $item = @{
            name            = $name
            excludeServices = @($exclude | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
        }
        $id = 0
        if ($entry.PSObject.Properties['Id'] -and $entry.Id) { $id = [int]$entry.Id }
        elseif ($entry.PSObject.Properties['id'] -and $entry.id) { $id = [int]$entry.id }
        if ($id -gt 0) {
            $item.id = $id
        }
        $items += $item
    }

    Save-JsonFile -Path $script:StacksPath -Value @{ stacks = $items }
}

function Test-StackwatchConfigured {
    Initialize-StackwatchStorage

    try {
        $settings = Get-JsonFile -Path $script:SettingsPath
        if ([string]::IsNullOrWhiteSpace([string]$settings.portainerUrl)) {
            return $false
        }
        $token = (Get-Content -LiteralPath $script:TokenPath -Raw -Encoding UTF8).Trim()
        if ([string]::IsNullOrWhiteSpace($token)) {
            return $false
        }
        $entries = @(Get-WatchedStackEntries)
        return $entries.Count -gt 0
    }
    catch {
        return $false
    }
}

function Connect-PortainerSession {
    param(
        [string]$PortainerUrl,
        [string]$Token
    )

    if ([string]::IsNullOrWhiteSpace($PortainerUrl)) {
        $settings = Get-StackwatchSettings
        $PortainerUrl = [string]$settings.portainerUrl
    }
    if ([string]::IsNullOrWhiteSpace($Token)) {
        $Token = Get-ApiToken
    }

    $script:PortainerUrl = $PortainerUrl.Trim().TrimEnd('/')
    if ([string]::IsNullOrWhiteSpace($script:PortainerUrl)) {
        throw 'В settings.json не задан portainerUrl'
    }

    $script:ApiHeaders = @{
        'X-API-Key' = $Token.Trim()
        'Accept'    = 'application/json'
    }
}

function Get-PortainerStackCatalog {
    $allStacks = ConvertTo-ItemArray (Invoke-Portainer -Method GET -Path '/api/stacks')
    $endpointIds = @($allStacks | ForEach-Object { [int]$_.EndpointId } | Select-Object -Unique)
    $containersByEndpoint = @{}
    foreach ($endpointId in $endpointIds) {
        $containersByEndpoint[[int]$endpointId] = ConvertTo-ItemArray (Invoke-Portainer -Method GET -Path "/api/endpoints/$endpointId/docker/containers/json?all=true")
    }

    $nameCounts = @{}
    foreach ($stack in $allStacks) {
        $key = ([string]$stack.Name).ToLowerInvariant()
        if (-not $nameCounts.ContainsKey($key)) { $nameCounts[$key] = 0 }
        $nameCounts[$key]++
    }

    $catalog = New-Object System.Collections.Generic.List[object]
    foreach ($stack in ($allStacks | Sort-Object Name, Id)) {
        $endpointId = [int]$stack.EndpointId
        $containers = @(Get-StackContainers -EndpointId $endpointId -Stack $stack -AllContainers $containersByEndpoint[$endpointId] -IdOnly)
        $running = @($containers | Where-Object { $_.State -eq 'running' }).Count -gt 0
        $catalog.Add([pscustomobject]@{
                Id            = [int]$stack.Id
                Name          = [string]$stack.Name
                Status        = [int]$stack.Status
                EndpointId    = $endpointId
                IsRunning     = $running
                DuplicateName = $nameCounts[([string]$stack.Name).ToLowerInvariant()] -gt 1
            })
    }

    return $catalog.ToArray()
}

function Get-StackServiceNames {
    param([Parameter(Mandatory = $true)][int]$StackId)

    $fresh = Invoke-Portainer -Method GET -Path "/api/stacks/$StackId"
    $file = Invoke-Portainer -Method GET -Path "/api/stacks/$StackId/file"
    $envMap = ConvertTo-EnvMap -EnvList $fresh.Env
    $images = @(Get-ComposeImages -ComposeText ([string]$file.StackFileContent) -EnvMap $envMap)
    $names = New-Object System.Collections.Generic.List[string]
    foreach ($image in $images) {
        $service = [string]$image.Service
        if ([string]::IsNullOrWhiteSpace($service)) { continue }
        if (-not ($names -contains $service)) {
            $names.Add($service)
        }
    }
    return $names.ToArray()
}

function Test-ExcludedService {
    param(
        [string]$Service,
        [string[]]$ExcludeServices
    )

    if ([string]::IsNullOrWhiteSpace($Service)) {
        return $false
    }

    foreach ($item in @($ExcludeServices)) {
        if ([string]::IsNullOrWhiteSpace($item)) { continue }
        if ($Service.ToLowerInvariant() -eq ([string]$item).ToLowerInvariant()) {
            return $true
        }
    }

    return $false
}

function ConvertTo-ItemArray {
    param($Value)

    if ($null -eq $Value) {
        return @()
    }

    $items = @($Value)
    if ($items.Count -eq 1 -and $items[0] -is [System.Array]) {
        return @($items[0])
    }

    return $items
}

function Invoke-Portainer {
    param(
        [Parameter(Mandatory = $true)][ValidateSet('GET', 'PUT', 'POST')][string]$Method,
        [Parameter(Mandatory = $true)][string]$Path,
        [object]$Body
    )

    $uri = '{0}{1}' -f $script:PortainerUrl.TrimEnd('/'), $Path
    $params = @{
        Method      = $Method
        Uri         = $uri
        Headers     = $script:ApiHeaders
        TimeoutSec  = 120
    }

    if ($null -ne $Body) {
        $params.ContentType = 'application/json; charset=utf-8'
        $params.Body = ($Body | ConvertTo-Json -Depth 20 -Compress)
    }

    try {
        return Invoke-RestMethod @params
    }
    catch {
        $detail = $_.Exception.Message
        if ($_.ErrorDetails -and $_.ErrorDetails.Message) {
            $detail = $_.ErrorDetails.Message
        }
        throw "Portainer $Method $Path : $detail"
    }
}

function Get-HttpClient {
    if ($null -eq $script:Http) {
        Add-Type -AssemblyName System.Net.Http
        $script:Http = [System.Net.Http.HttpClient]::new()
        $script:Http.Timeout = [TimeSpan]::FromSeconds(45)
        $script:Http.DefaultRequestHeaders.UserAgent.ParseAdd('portainer-stack-updater')
    }

    return $script:Http
}

function Get-LabelValue {
    param(
        $Labels,
        [Parameter(Mandatory = $true)][string]$Name
    )

    if ($null -eq $Labels) {
        return ''
    }

    if ($Labels -is [System.Collections.IDictionary]) {
        if ($Labels.Contains($Name)) {
            return [string]$Labels[$Name]
        }
        return ''
    }

    $property = $Labels.PSObject.Properties[$Name]
    if ($null -eq $property) {
        return ''
    }

    return [string]$property.Value
}

function ConvertTo-EnvMap {
    param($EnvList)

    $map = @{}
    foreach ($item in @($EnvList)) {
        if ($null -eq $item) { continue }
        $name = [string]$item.name
        if ([string]::IsNullOrWhiteSpace($name)) {
            $name = [string]$item.Name
        }
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $value = [string]$item.value
        if ([string]::IsNullOrWhiteSpace($value) -and $null -ne $item.Value) {
            $value = [string]$item.Value
        }
        $map[$name] = $value
    }

    return $map
}

function Expand-ComposeValue {
    param(
        [Parameter(Mandatory = $true)][string]$Value,
        [Parameter(Mandatory = $true)][hashtable]$EnvMap
    )

    $expanded = [regex]::Replace($Value, '\$\{([A-Za-z_][A-Za-z0-9_]*)\:-([^}]*)\}', {
            param($match)
            $name = $match.Groups[1].Value
            $default = $match.Groups[2].Value
            if ($EnvMap.ContainsKey($name) -and -not [string]::IsNullOrWhiteSpace([string]$EnvMap[$name])) {
                return [string]$EnvMap[$name]
            }
            return $default
        })

    $expanded = [regex]::Replace($expanded, '\$\{([A-Za-z_][A-Za-z0-9_]*)\}', {
            param($match)
            $name = $match.Groups[1].Value
            if ($EnvMap.ContainsKey($name)) {
                return [string]$EnvMap[$name]
            }
            return ''
        })

    return $expanded.Trim().Trim('"').Trim("'")
}

function Get-ComposeImages {
    param(
        [Parameter(Mandatory = $true)][string]$ComposeText,
        [Parameter(Mandatory = $true)][hashtable]$EnvMap
    )

    $images = New-Object System.Collections.Generic.List[object]
    $service = ''

    foreach ($rawLine in ($ComposeText -split "`r?`n")) {
        $line = $rawLine.TrimEnd()
        if ($line -match '^\s*#' -or [string]::IsNullOrWhiteSpace($line)) {
            continue
        }

        if ($line -match '^  ([A-Za-z0-9._-]+):\s*$') {
            $service = $Matches[1]
            continue
        }

        if ($line -match '^\s*image:\s*(.+)$') {
            $image = Expand-ComposeValue -Value $Matches[1] -EnvMap $EnvMap
            if (-not [string]::IsNullOrWhiteSpace($image)) {
                $images.Add([pscustomobject]@{
                        Service = $service
                        Image   = $image
                    })
            }
        }
    }

    return $images
}

function ConvertTo-ImageRef {
    param([Parameter(Mandatory = $true)][string]$Image)

    $value = $Image.Trim()
    $pin = $null
    if ($value -match '^(.*)@(sha256:[0-9a-fA-F]{64})$') {
        $pin = $Matches[2].ToLowerInvariant()
        $value = $Matches[1]
    }

    $tag = 'latest'
    $name = $value
    if ($value -match '^(.*?):([^:/]+)$') {
        $name = $Matches[1]
        $tag = $Matches[2]
    }

    $registry = 'registry-1.docker.io'
    $repository = $name
    $first = ($name -split '/', 2)[0]
    if ($first -match '[\.:]' -or $first -eq 'localhost') {
        $registry = $first.ToLowerInvariant()
        $repository = $name.Substring($first.Length + 1)
        if ($registry -eq 'docker.io') {
            $registry = 'registry-1.docker.io'
        }
    }
    elseif ($name -notmatch '/') {
        $repository = "library/$name"
    }

    return [pscustomobject]@{
        Original   = $Image
        Registry   = $registry
        Repository = $repository
        Tag        = $tag
        Pin        = $pin
        IsPinned   = -not [string]::IsNullOrWhiteSpace($pin)
    }
}

function Get-NormalizedImageKey {
    param([Parameter(Mandatory = $true)][string]$Image)

    $ref = ConvertTo-ImageRef -Image $Image
    $repo = $ref.Repository.ToLowerInvariant()
    if ($repo.StartsWith('library/')) {
        $repo = $repo.Substring(8)
    }

    if ($ref.IsPinned) {
        return '{0}@{1}' -f $repo, $ref.Pin
    }

    return '{0}:{1}' -f $repo, $ref.Tag.ToLowerInvariant()
}

function Test-IgnoredImage {
    param(
        [Parameter(Mandatory = $true)][string]$Image,
        [string[]]$IgnoreImages
    )

    $key = Get-NormalizedImageKey -Image $Image
    foreach ($item in @($IgnoreImages)) {
        if ([string]::IsNullOrWhiteSpace($item)) { continue }
        if ((Get-NormalizedImageKey -Image $item) -eq $key) {
            return $true
        }
        $plain = $item.Trim().ToLowerInvariant()
        if ($Image.ToLowerInvariant() -eq $plain) {
            return $true
        }
    }

    return $false
}

function Get-BearerChallenge {
    param([Parameter(Mandatory = $true)][string]$HeaderValue)

    $realm = $null
    $service = $null
    $scope = $null
    if ($HeaderValue -match 'realm="([^"]+)"') { $realm = $Matches[1] }
    if ($HeaderValue -match 'service="([^"]+)"') { $service = $Matches[1] }
    if ($HeaderValue -match 'scope="([^"]+)"') { $scope = $Matches[1] }

    return [pscustomobject]@{
        Realm   = $realm
        Service = $service
        Scope   = $scope
    }
}

function Get-RegistryToken {
    param(
        [Parameter(Mandatory = $true)][string]$Realm,
        [string]$Service,
        [string]$Scope
    )

    $cacheKey = '{0}|{1}|{2}' -f $Realm, $Service, $Scope
    if ($script:RegistryTokens.ContainsKey($cacheKey)) {
        return $script:RegistryTokens[$cacheKey]
    }

    $query = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Service)) {
        $query.Add('service=' + [uri]::EscapeDataString($Service))
    }
    if (-not [string]::IsNullOrWhiteSpace($Scope)) {
        $query.Add('scope=' + [uri]::EscapeDataString($Scope))
    }

    $uri = $Realm
    if ($query.Count -gt 0) {
        $uri = '{0}?{1}' -f $Realm, ($query -join '&')
    }

    $client = Get-HttpClient
    $response = $client.GetAsync($uri).Result
    $body = $response.Content.ReadAsStringAsync().Result
    if (-not $response.IsSuccessStatusCode) {
        throw "Не удалось получить токен registry: HTTP $([int]$response.StatusCode)"
    }

    $json = $body | ConvertFrom-Json
    $token = [string]$json.token
    if ([string]::IsNullOrWhiteSpace($token)) {
        $token = [string]$json.access_token
    }
    if ([string]::IsNullOrWhiteSpace($token)) {
        throw 'Registry не вернул bearer token'
    }

    $script:RegistryTokens[$cacheKey] = $token
    return $token
}

function Get-RegistryDigest {
    param([Parameter(Mandatory = $true)]$ImageRef)

    $cacheKey = '{0}/{1}:{2}' -f $ImageRef.Registry, $ImageRef.Repository, $ImageRef.Tag
    if ($script:RegistryDigests.ContainsKey($cacheKey)) {
        return $script:RegistryDigests[$cacheKey]
    }

    $client = Get-HttpClient
    $uri = 'https://{0}/v2/{1}/manifests/{2}' -f $ImageRef.Registry, $ImageRef.Repository, $ImageRef.Tag
    $accept = 'application/vnd.docker.distribution.manifest.v2+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.oci.image.index.v1+json'

    $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Get, $uri)
    [void]$request.Headers.TryAddWithoutValidation('Accept', $accept)
    $response = $client.SendAsync($request).Result

    if ([int]$response.StatusCode -eq 401) {
        $challengeHeader = $null
        if ($response.Headers.WwwAuthenticate) {
            $challengeHeader = ($response.Headers.WwwAuthenticate | Select-Object -First 1).ToString()
        }
        if ([string]::IsNullOrWhiteSpace($challengeHeader)) {
            throw "Registry запросил авторизацию без WWW-Authenticate: $cacheKey"
        }

        $challenge = Get-BearerChallenge -HeaderValue $challengeHeader
        if ([string]::IsNullOrWhiteSpace($challenge.Realm)) {
            throw "Не разобран WWW-Authenticate для $cacheKey"
        }

        $token = Get-RegistryToken -Realm $challenge.Realm -Service $challenge.Service -Scope $challenge.Scope
        $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Get, $uri)
        [void]$request.Headers.TryAddWithoutValidation('Accept', $accept)
        $request.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $token)
        $response = $client.SendAsync($request).Result
    }

    if (-not $response.IsSuccessStatusCode) {
        throw "Registry $($ImageRef.Registry) вернул HTTP $([int]$response.StatusCode) для $cacheKey"
    }

    $digest = $null
    if ($response.Headers.Contains('Docker-Content-Digest')) {
        $digest = ($response.Headers.GetValues('Docker-Content-Digest') | Select-Object -First 1)
    }
    if ([string]::IsNullOrWhiteSpace($digest)) {
        throw "Registry не вернул Docker-Content-Digest для $cacheKey"
    }

    $digest = $digest.ToLowerInvariant()
    $script:RegistryDigests[$cacheKey] = $digest
    return $digest
}

function Get-LocalDigests {
    param(
        [Parameter(Mandatory = $true)][int]$EndpointId,
        [Parameter(Mandatory = $true)][string]$ImageId
    )

    $encoded = [uri]::EscapeDataString($ImageId)
    $image = Invoke-Portainer -Method GET -Path "/api/endpoints/$EndpointId/docker/images/$encoded/json"
    $digests = New-Object System.Collections.Generic.List[string]
    foreach ($item in @($image.RepoDigests)) {
        if ([string]::IsNullOrWhiteSpace($item)) { continue }
        if ($item -match '@(sha256:[0-9a-fA-F]{64})$') {
            $digests.Add($Matches[1].ToLowerInvariant())
        }
    }

    return [pscustomobject]@{
        Id      = [string]$image.Id
        Digests = @($digests)
    }
}

function Test-ContainerBelongsToStackId {
    param(
        [Parameter(Mandatory = $true)]$Container,
        [Parameter(Mandatory = $true)][string]$StackId
    )

    $configFiles = Get-LabelValue -Labels $Container.Labels -Name 'com.docker.compose.project.config_files'
    $workingDir = Get-LabelValue -Labels $Container.Labels -Name 'com.docker.compose.project.working_dir'
    return ($configFiles -match "/compose/$StackId/") -or ($workingDir -match "/compose/$StackId(/|$)")
}

function Get-StackContainers {
    param(
        [Parameter(Mandatory = $true)][int]$EndpointId,
        [Parameter(Mandatory = $true)]$Stack,
        [object[]]$AllContainers,
        [switch]$IdOnly
    )

    $stackId = [string]$Stack.Id
    $stackName = [string]$Stack.Name
    $matched = @()
    $byIdOnly = @()

    foreach ($container in @($AllContainers)) {
        if ($null -eq $container.Labels) { continue }

        $byId = Test-ContainerBelongsToStackId -Container $container -StackId $stackId
        $project = Get-LabelValue -Labels $container.Labels -Name 'com.docker.compose.project'
        $byName = $project -and ($project.ToLowerInvariant() -eq $stackName.ToLowerInvariant())

        if ($byId) {
            $byIdOnly += $container
        }
        if ($byId -or $byName) {
            $matched += $container
        }
    }

    if ($IdOnly -or $byIdOnly.Count -gt 0) {
        return $byIdOnly
    }

    return $matched
}

function Resolve-TargetStack {
    param(
        [Parameter(Mandatory = $true)][string]$WantedName,
        [Parameter(Mandatory = $true)][object[]]$AllStacks,
        [object[]]$AllContainers
    )

    $candidates = @($AllStacks | Where-Object { $_.Name.ToLowerInvariant() -eq $WantedName.ToLowerInvariant() })
    if ($candidates.Count -eq 0) {
        return $null
    }
    if ($candidates.Count -eq 1) {
        return $candidates[0]
    }

    $withRunning = @()
    foreach ($candidate in $candidates) {
        $containers = @(Get-StackContainers -EndpointId ([int]$candidate.EndpointId) -Stack $candidate -AllContainers $AllContainers -IdOnly)
        $running = @($containers | Where-Object { $_.State -eq 'running' })
        if ($running.Count -gt 0) {
            $withRunning += $candidate
        }
    }

    if ($withRunning.Count -eq 1) {
        return $withRunning[0]
    }

    $active = @($candidates | Where-Object { [int]$_.Status -eq 1 })
    if ($active.Count -eq 1) {
        return $active[0]
    }

    $ids = ($candidates | ForEach-Object { '{0} (status {1})' -f $_.Id, $_.Status }) -join ', '
    throw "Имя стека '$WantedName' неоднозначно: $ids"
}

function Get-PortainerImageStatus {
    param([Parameter(Mandatory = $true)][int]$StackId)

    try {
        $status = Invoke-Portainer -Method GET -Path "/api/stacks/$StackId/images_status?refresh=true"
        return [string]$status.Status
    }
    catch {
        return ''
    }
}

function Get-ImageCheckResult {
    param(
        [Parameter(Mandatory = $true)]$ComposeImage,
        [Parameter(Mandatory = $true)][int]$EndpointId,
        [object[]]$StackContainers,
        [string[]]$IgnoreImages,
        [string[]]$ExcludeServices
    )

    $image = [string]$ComposeImage.Image
    $ref = ConvertTo-ImageRef -Image $image
    $result = [ordered]@{
        Service         = [string]$ComposeImage.Service
        Image           = $image
        Status          = 'ошибка проверки'
        Detail          = ''
        NeedsUpdate     = $false
        PortainerHint   = ''
    }

    if (Test-ExcludedService -Service ([string]$ComposeImage.Service) -ExcludeServices $ExcludeServices) {
        $result.Status = 'пропущен'
        $result.Detail = 'исключён в настройках'
        return [pscustomobject]$result
    }

    if (Test-IgnoredImage -Image $image -IgnoreImages $IgnoreImages) {
        $result.Status = 'пропущен'
        $result.Detail = 'есть в ignoreImages'
        return [pscustomobject]$result
    }

    $container = $null
    foreach ($item in @($StackContainers)) {
        $service = Get-LabelValue -Labels $item.Labels -Name 'com.docker.compose.service'
        if ($service -and $ComposeImage.Service -and ($service -eq $ComposeImage.Service)) {
            $container = $item
            break
        }
    }

    if ($null -eq $container) {
        $result.Status = 'ошибка проверки'
        $result.Detail = 'контейнер сервиса не найден'
        return [pscustomobject]$result
    }

    try {
        $local = Get-LocalDigests -EndpointId $EndpointId -ImageId ([string]$container.ImageID)
    }
    catch {
        $result.Detail = $_.Exception.Message
        return [pscustomobject]$result
    }

    if ($ref.IsPinned) {
        if ($local.Digests -contains $ref.Pin) {
            $result.Status = 'закреплён'
            $result.Detail = $ref.Pin
        }
        else {
            $result.Status = 'pin не совпадает'
            $result.Detail = 'локальный digest отличается от pin в compose'
        }
        return [pscustomobject]$result
    }

    if ($local.Digests.Count -eq 0) {
        $result.Status = 'неизвестен'
        $result.Detail = 'у локального образа нет RepoDigests'
        return [pscustomobject]$result
    }

    try {
        $remote = Get-RegistryDigest -ImageRef $ref
    }
    catch {
        $result.Detail = $_.Exception.Message
        return [pscustomobject]$result
    }

    if ($local.Digests -contains $remote) {
        $result.Status = 'актуален'
        $result.Detail = $remote
    }
    else {
        $result.Status = 'есть обновление'
        $result.Detail = 'локально {0}; registry {1}' -f ($local.Digests -join ', '), $remote
        $result.NeedsUpdate = $true
    }

    return [pscustomobject]$result
}

function Get-DeploymentErrorMessage {
    param($Stack)

    $items = @()
    if ($Stack.PSObject.Properties['DeploymentStatus'] -and $Stack.DeploymentStatus) {
        $items = @($Stack.DeploymentStatus)
    }
    if ($items.Count -eq 0) {
        return 'деплой завершился с ошибкой'
    }

    $last = $items[-1]
    if ($last.PSObject.Properties['Message'] -and -not [string]::IsNullOrWhiteSpace([string]$last.Message)) {
        return [string]$last.Message
    }

    return 'деплой завершился с ошибкой'
}

function Wait-StackReady {
    param(
        [Parameter(Mandatory = $true)][int]$StackId,
        [int]$TimeoutSec = 600,
        [string]$StackName = ''
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do {
        $stack = Invoke-Portainer -Method GET -Path "/api/stacks/$StackId"
        $status = [int]$stack.Status
        if ($status -eq 1) {
            return $stack
        }
        if ($status -eq 4) {
            throw ("Стек {0}: {1}" -f $StackName, (Get-DeploymentErrorMessage -Stack $stack))
        }
        Start-Sleep -Seconds 2
    } while ((Get-Date) -lt $deadline)

    throw "Стек $StackId не вернулся в active за $TimeoutSec с"
}

function Get-PullReference {
    param([Parameter(Mandatory = $true)][string]$Image)

    $ref = ConvertTo-ImageRef -Image $Image
    if ($ref.IsPinned) {
        return ('{0}@{1}' -f ($Image -split '@')[0], $ref.Pin)
    }
    return $Image
}

function Pull-ImageWithProgress {
    param(
        [Parameter(Mandatory = $true)][int]$EndpointId,
        [Parameter(Mandatory = $true)][string]$Image,
        [Parameter(Mandatory = $true)][scriptblock]$OnLayerProgress
    )

    $pullRef = Get-PullReference -Image $Image
    $uri = '{0}/api/endpoints/{1}/docker/images/create?fromImage={2}' -f $script:PortainerUrl.TrimEnd('/'), $EndpointId, [uri]::EscapeDataString($pullRef)
    $request = [System.Net.HttpWebRequest]::Create($uri)
    $request.Method = 'POST'
    $request.Timeout = 600000
    $request.ReadWriteTimeout = 600000
    $request.Headers.Add('X-API-Key', [string]$script:ApiHeaders['X-API-Key'])
    $request.Accept = 'application/json'

    $response = $null
    $reader = $null
    try {
        try {
            $response = $request.GetResponse()
        }
        catch [System.Net.WebException] {
            $detail = $_.Exception.Message
            if ($_.Exception.Response) {
                $errorReader = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())
                try {
                    $body = $errorReader.ReadToEnd()
                    if (-not [string]::IsNullOrWhiteSpace($body)) {
                        $detail = $body.Trim()
                    }
                }
                finally {
                    $errorReader.Dispose()
                    $_.Exception.Response.Dispose()
                }
            }
            throw ("Не удалось скачать {0}: {1}" -f $pullRef, $detail)
        }
        $reader = New-Object System.IO.StreamReader($response.GetResponseStream())
        $layers = @{}

        while ($null -ne ($line = $reader.ReadLine())) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            $item = $line | ConvertFrom-Json

            if ($item.PSObject.Properties['error'] -and -not [string]::IsNullOrWhiteSpace([string]$item.error)) {
                throw [string]$item.error
            }

            $layerId = ''
            if ($item.PSObject.Properties['id']) {
                $layerId = [string]$item.id
            }
            if ([string]::IsNullOrWhiteSpace($layerId)) {
                continue
            }

            if (-not $layers.ContainsKey($layerId)) {
                $layers[$layerId] = @{ Current = [int64]0; Total = [int64]0; Done = $false }
            }

            $status = ''
            if ($item.PSObject.Properties['status']) {
                $status = [string]$item.status
            }

            if ($item.PSObject.Properties['progressDetail'] -and $item.progressDetail) {
                if ($item.progressDetail.PSObject.Properties['current'] -and $null -ne $item.progressDetail.current) {
                    $layers[$layerId].Current = [int64]$item.progressDetail.current
                }
                if ($item.progressDetail.PSObject.Properties['total'] -and $null -ne $item.progressDetail.total) {
                    $layers[$layerId].Total = [int64]$item.progressDetail.total
                }
            }

            if ($status -in @('Already exists', 'Pull complete', 'Download complete')) {
                $layers[$layerId].Done = $true
                if ($layers[$layerId].Total -gt 0) {
                    $layers[$layerId].Current = $layers[$layerId].Total
                }
            }

            $currentSum = [int64]0
            $totalSum = [int64]0
            $known = $false
            foreach ($layer in $layers.Values) {
                if ($layer.Total -gt 0) {
                    $known = $true
                    $totalSum += [int64]$layer.Total
                    $currentSum += [int64]$layer.Current
                }
                elseif ($layer.Done) {
                    $known = $true
                }
            }

            $percent = -1
            if ($known -and $totalSum -gt 0) {
                $percent = [Math]::Min(100, [Math]::Round(($currentSum / [double]$totalSum) * 100, 1))
            }
            elseif ($known) {
                $doneCount = @($layers.Values | Where-Object { $_.Done }).Count
                $percent = [Math]::Round(($doneCount / [double][Math]::Max(1, $layers.Count)) * 100, 1)
            }

            & $OnLayerProgress $percent $status
        }
    }
    finally {
        if ($null -ne $reader) { $reader.Dispose() }
        if ($null -ne $response) { $response.Dispose() }
    }
}

function Update-Stack {
    param(
        [Parameter(Mandatory = $true)]$Stack,
        [object[]]$Images,
        [int]$StackIndex = 1,
        [int]$StackTotal = 1
    )

    $stackId = [int]$Stack.Id
    $endpointId = [int]$Stack.EndpointId
    $fresh = Invoke-Portainer -Method GET -Path "/api/stacks/$stackId"
    $stackName = [string]$fresh.Name
    $imageList = @($Images | Where-Object { $_ -and $_.Image -and $_.Status -ne 'пропущен' })
    $steps = [Math]::Max(1, $imageList.Count + 1)

    for ($i = 0; $i -lt $imageList.Count; $i++) {
        $imageName = [string]$imageList[$i].Image
        $message = 'Скачивание {0}: {1}' -f $stackName, $imageName
        Write-Log $message
        Send-StackProgress -Type 'pull-progress' -Message $message -Current $StackIndex -Total $StackTotal -Percent ((($StackIndex - 1) + ($i / [double]$steps)) / [double]$StackTotal * 100) -Report $Stack

        $imageIndex = $i
        Pull-ImageWithProgress -EndpointId $endpointId -Image $imageName -OnLayerProgress {
            param($layerPercent, $layerStatus)
            $fraction = $imageIndex / [double]$steps
            if ($layerPercent -ge 0) {
                $fraction = ($imageIndex + ($layerPercent / 100)) / [double]$steps
            }
            $overall = ((($StackIndex - 1) + $fraction) / [double]$StackTotal) * 100
            $progressMessage = 'Скачивание {0}: {1}' -f $stackName, $imageName
            if ($layerPercent -ge 0) {
                $progressMessage = '{0} ({1}%)' -f $progressMessage, [int][Math]::Round($layerPercent)
            }
            Send-StackProgress -Type 'pull-progress' -Message $progressMessage -Current $StackIndex -Total $StackTotal -Percent $overall -Report $Stack
        }
    }

    $redeployMessage = 'Переразвёртывание стека {0}' -f $stackName
    Write-Log $redeployMessage
    $redeployPercent = ((($StackIndex - 1) + ($imageList.Count / [double]$steps)) / [double]$StackTotal) * 100
    Send-StackProgress -Type 'redeploy-progress' -Message $redeployMessage -Current $StackIndex -Total $StackTotal -Percent $redeployPercent -Report $Stack

    if ($fresh.GitConfig -and -not $fresh.IsDetachedFromGit) {
        $body = @{
            RepullImageAndRedeploy = $true
            PullImage              = $true
            Prune                  = $false
        }
        if ($fresh.Env) {
            $body.Env = $fresh.Env
        }
        Invoke-Portainer -Method PUT -Path "/api/stacks/$stackId/git/redeploy?endpointId=$endpointId" -Body $body | Out-Null
    }
    else {
        $file = Invoke-Portainer -Method GET -Path "/api/stacks/$stackId/file"
        $body = @{
            StackFileContent       = [string]$file.StackFileContent
            Env                    = @($fresh.Env)
            RepullImageAndRedeploy = $true
            PullImage              = $true
            Prune                  = $false
        }
        Invoke-Portainer -Method PUT -Path "/api/stacks/${stackId}?endpointId=$endpointId" -Body $body | Out-Null
    }

    Wait-StackReady -StackId $stackId -StackName $stackName | Out-Null
}

function Show-Usage {
    Write-Host 'Использование:'
    Write-Host '  Start-Stackwatch.Console.bat              проверить и предложить обновить устаревшие'
    Write-Host '  Start-Stackwatch.Console.bat check        только проверка'
    Write-Host '  Start-Stackwatch.Console.bat force        обновить все стеки из конфига'
    Write-Host '  Start-Stackwatch.Console.bat plex         проверить или обновить один стек'
    Write-Host '  Start-Stackwatch.Console.bat check plex   проверить один стек'
}

function Get-StackReportSummary {
    param([Parameter(Mandatory = $true)]$Report)

    $parts = foreach ($image in @($Report.Images)) {
        '{0}: {1}' -f $image.Service, $image.Status
    }
    return ($parts -join '; ')
}

function Test-ImageNeedsAttention {
    param([Parameter(Mandatory = $true)]$Image)

    return $Image.Status -notin @('актуален', 'закреплён', 'пропущен')
}

function Get-StackErrorSummary {
    param([Parameter(Mandatory = $true)]$Report)

    $parts = foreach ($image in @($Report.Images)) {
        if (-not (Test-ImageNeedsAttention -Image $image)) { continue }
        $detail = [string]$image.Detail
        if ([string]::IsNullOrWhiteSpace($detail)) {
            '{0}: {1}' -f $image.Service, $image.Status
        }
        else {
            '{0}: {1} — {2}' -f $image.Service, $image.Status, $detail
        }
    }

    if (@($parts).Count -eq 0) {
        return '—'
    }

    return ($parts -join '; ')
}

function Write-StackImageLog {
    param([Parameter(Mandatory = $true)]$Report)

    foreach ($image in @($Report.Images)) {
        $detail = [string]$image.Detail
        $line = '  {0} | {1} | {2}' -f $image.Service, $image.Status, $image.Image
        if (-not [string]::IsNullOrWhiteSpace($detail)) {
            $line = '{0} | {1}' -f $line, $detail
        }

        if (Test-ImageNeedsAttention -Image $image) {
            Write-Log $line -Level WARN
        }
        else {
            Write-Log $line
        }
    }
}

function Initialize-StackUpdater {
    param(
        [string]$OnlyStack,
        [scriptblock]$OnProgress
    )

    Initialize-StackwatchStorage
    if (-not (Test-StackwatchConfigured)) {
        throw 'Приложение ещё не настроено. Откройте Start-Stackwatch.bat и завершите первоначальную настройку.'
    }

    $settings = Get-JsonFile -Path $script:SettingsPath
    Connect-PortainerSession -PortainerUrl ([string]$settings.portainerUrl) -Token (Get-ApiToken)

    $entries = @(Get-WatchedStackEntries)
    if ($entries.Count -eq 0) {
        throw 'В stacks.json пустой список stacks'
    }
    if ($OnlyStack) {
        $entries = @($entries | Where-Object { $_.Name.ToLowerInvariant() -eq $OnlyStack.ToLowerInvariant() })
        if ($entries.Count -eq 0) {
            $entries = @([pscustomobject]@{
                    Name            = $OnlyStack
                    Id              = 0
                    ExcludeServices = @()
                })
        }
    }

    $ignoreImages = @()
    if ($settings.PSObject.Properties['ignoreImages'] -and $settings.ignoreImages) {
        $ignoreImages = @($settings.ignoreImages)
    }

    $excludeMap = @{}
    foreach ($entry in $entries) {
        $excludeMap[$entry.Name.ToLowerInvariant()] = @($entry.ExcludeServices)
    }

    $script:WantedStacks = $entries
    $script:IgnoreImages = $ignoreImages
    $script:ExcludeServicesByStack = $excludeMap
    $script:ProgressCallback = $OnProgress
    $script:RegistryTokens = @{}
    $script:RegistryDigests = @{}
}

function Close-StackUpdater {
    $script:ProgressCallback = $null
    if ($null -ne $script:Http) {
        $script:Http.Dispose()
        $script:Http = $null
    }
}

function Invoke-StackCheck {
    $wantedStacks = @($script:WantedStacks)
    $total = $wantedStacks.Count
    Send-StackProgress -Type 'check-start' -Message 'Начинаю проверку стеков' -Current 0 -Total $total
    Write-Log "Portainer: $($script:PortainerUrl)"

    $allStacks = ConvertTo-ItemArray (Invoke-Portainer -Method GET -Path '/api/stacks')
    $endpointIds = @($allStacks | ForEach-Object { [int]$_.EndpointId } | Select-Object -Unique)
    $containersByEndpoint = @{}
    foreach ($endpointId in $endpointIds) {
        $containersByEndpoint[[int]$endpointId] = ConvertTo-ItemArray (Invoke-Portainer -Method GET -Path "/api/endpoints/$endpointId/docker/containers/json?all=true")
    }

    $missing = New-Object System.Collections.Generic.List[string]
    $reports = New-Object System.Collections.Generic.List[object]
    $index = 0

    foreach ($wanted in $wantedStacks) {
        $index++
        $wantedName = [string]$wanted
        $wantedId = 0
        $excludeServices = @()
        if ($wanted -isnot [string]) {
            $wantedName = [string]$wanted.Name
            if ($wanted.PSObject.Properties['Id'] -and $wanted.Id) {
                $wantedId = [int]$wanted.Id
            }
            if ($wanted.PSObject.Properties['ExcludeServices'] -and $wanted.ExcludeServices) {
                $excludeServices = @($wanted.ExcludeServices)
            }
        }
        if ($script:ExcludeServicesByStack.ContainsKey($wantedName.ToLowerInvariant())) {
            $excludeServices = @($script:ExcludeServicesByStack[$wantedName.ToLowerInvariant()])
        }

        $allContainers = @()
        foreach ($endpointId in $endpointIds) {
            $allContainers += $containersByEndpoint[[int]$endpointId]
        }

        $stack = $null
        if ($wantedId -gt 0) {
            $stack = @($allStacks | Where-Object { [int]$_.Id -eq $wantedId }) | Select-Object -First 1
        }
        if ($null -eq $stack) {
            $stack = Resolve-TargetStack -WantedName $wantedName -AllStacks $allStacks -AllContainers $allContainers
        }
        if ($null -eq $stack) {
            $missing.Add($wantedName)
            continue
        }

        $endpointId = [int]$stack.EndpointId
        $stackContainers = @(Get-StackContainers -EndpointId $endpointId -Stack $stack -AllContainers $containersByEndpoint[$endpointId])
        $fresh = Invoke-Portainer -Method GET -Path "/api/stacks/$($stack.Id)"
        $file = Invoke-Portainer -Method GET -Path "/api/stacks/$($stack.Id)/file"
        $envMap = ConvertTo-EnvMap -EnvList $fresh.Env
        $composeImages = @(Get-ComposeImages -ComposeText ([string]$file.StackFileContent) -EnvMap $envMap)
        $portainerStatus = Get-PortainerImageStatus -StackId ([int]$stack.Id)

        $message = 'Проверка стека {0} ({1} из {2})' -f $stack.Name, $index, $total
        Write-Log $message
        Send-StackProgress -Type 'check-stack' -Message $message -Current $index -Total $total

        $imageResults = @()
        foreach ($composeImage in $composeImages) {
            $imageResults += Get-ImageCheckResult -ComposeImage $composeImage -EndpointId $endpointId -StackContainers $stackContainers -IgnoreImages $script:IgnoreImages -ExcludeServices $excludeServices
        }

        $needsUpdate = @($imageResults | Where-Object { $_.NeedsUpdate }).Count -gt 0
        $ourStatus = 'актуален'
        if (@($imageResults | Where-Object { $_.Status -eq 'есть обновление' }).Count -gt 0) {
            $ourStatus = 'есть обновление'
        }
        elseif (@($imageResults | Where-Object { $_.Status -in @('ошибка проверки', 'неизвестен', 'pin не совпадает') }).Count -gt 0) {
            $ourStatus = 'ошибка проверки'
        }
        elseif (@($imageResults | Where-Object { $_.Status -eq 'закреплён' }).Count -gt 0 -and @($imageResults | Where-Object { $_.Status -eq 'актуален' }).Count -eq 0) {
            $ourStatus = 'закреплён'
        }

        $falsePositive = ($portainerStatus -eq 'outdated' -and -not $needsUpdate)
        $report = [pscustomobject]@{
            Name            = [string]$stack.Name
            Id              = [int]$stack.Id
            EndpointId      = $endpointId
            Stack           = $fresh
            OurStatus       = $ourStatus
            PortainerStatus = $portainerStatus
            FalsePositive   = $falsePositive
            NeedsUpdate     = $needsUpdate
            Images          = $imageResults
            Summary         = ''
            ErrorSummary    = ''
        }
        $report.Summary = Get-StackReportSummary -Report $report
        $report.ErrorSummary = Get-StackErrorSummary -Report $report
        $reports.Add($report)
        Write-StackImageLog -Report $report

        $resultMessage = '{0}: {1}' -f $report.Name, $report.OurStatus
        if ($report.FalsePositive) {
            $resultMessage = '{0} | Portainer: ложный outdated' -f $resultMessage
        }
        if ($report.ErrorSummary -ne '—') {
            $resultMessage = '{0} | {1}' -f $resultMessage, $report.ErrorSummary
        }
        Send-StackProgress -Type 'check-result' -Message $resultMessage -Current $index -Total $total -Report $report
    }

    if ($missing.Count -gt 0) {
        $available = ($allStacks | Sort-Object Name | ForEach-Object { $_.Name } | Select-Object -Unique) -join ', '
        throw ("Не найдены стеки: {0}. Доступные имена: {1}" -f ($missing -join ', '), $available)
    }

    Send-StackProgress -Type 'check-done' -Message 'Проверка завершена' -Current $total -Total $total
    return $reports.ToArray()
}

function Invoke-StackUpdates {
    param(
        [Parameter(Mandatory = $true)][object[]]$Reports
    )

    $items = @($Reports)
    $total = $items.Count
    $failed = New-Object System.Collections.Generic.List[string]
    $index = 0

    Send-StackProgress -Type 'update-start' -Message 'Начинаю обновление стеков' -Current 0 -Total $total

    foreach ($report in $items) {
        $index++
        try {
            $message = 'Обновление стека {0} ({1} из {2})' -f $report.Name, $index, $total
            Write-Log $message
            Send-StackProgress -Type 'update-stack' -Message $message -Current $index -Total $total -Report $report
            Update-Stack -Stack $report.Stack -Images @($report.Images) -StackIndex $index -StackTotal $total
            Write-Log ("Стек {0} обновлён." -f $report.Name)
            Send-StackProgress -Type 'update-done' -Message ("Стек {0} обновлён." -f $report.Name) -Current $index -Total $total -Report $report
        }
        catch {
            $failed.Add($report.Name)
            $errorMessage = "Не удалось обновить {0}: {1}" -f $report.Name, $_.Exception.Message
            Write-Log $errorMessage -Level ERROR
            Send-StackProgress -Type 'error' -Message $errorMessage -Current $index -Total $total -Report $report
        }
    }

    if ($failed.Count -gt 0) {
        throw ("Ошибки обновления: {0}" -f ($failed -join ', '))
    }

    Send-StackProgress -Type 'done' -Message 'Готово.' -Current $total -Total $total
}

function Write-ConsoleReports {
    param([Parameter(Mandatory = $true)][object[]]$Reports)

    Write-Host ''
    Write-Host 'Результат проверки:'
    foreach ($report in $Reports) {
        $suffix = ''
        if ($report.FalsePositive) {
            $suffix = ' | Portainer: ложный outdated'
        }
        elseif (-not [string]::IsNullOrWhiteSpace($report.PortainerStatus)) {
            $suffix = ' | Portainer: {0}' -f $report.PortainerStatus
        }

        $color = 'Green'
        if ($report.NeedsUpdate) { $color = 'Yellow' }
        elseif ($report.OurStatus -eq 'ошибка проверки') { $color = 'Red' }
        Write-Host ('[{0}] {1}{2}' -f $report.OurStatus, $report.Name, $suffix) -ForegroundColor $color

        foreach ($image in $report.Images) {
            Write-Host ('    {0,-26} {1,-16} {2}' -f $image.Service, $image.Status, $image.Image)
            if ((Test-ImageNeedsAttention -Image $image) -and -not [string]::IsNullOrWhiteSpace($image.Detail)) {
                Write-Host ('                           {0}' -f $image.Detail) -ForegroundColor DarkGray
            }
        }
    }
}

if ($AsLibrary) {
    return
}

# --- main ---

$mode = 'update'
$onlyStack = $null
foreach ($arg in @($Arguments)) {
    if ([string]::IsNullOrWhiteSpace($arg)) { continue }
    switch -Regex ($arg.Trim()) {
        '^(?i)check$' { $mode = 'check'; continue }
        '^(?i)force$' { $mode = 'force'; continue }
        '^(?i)help$|^(?i)/\?$|^(?i)-h$' { Show-Usage; exit 0 }
        default {
            if ($null -ne $onlyStack) {
                throw "Лишний аргумент: $arg"
            }
            $onlyStack = $arg.Trim()
        }
    }
}

try {
    Initialize-StackwatchStorage
    Write-Log "Режим: $mode"
    Initialize-StackUpdater -OnlyStack $onlyStack
    $reports = @(Invoke-StackCheck)
    Write-ConsoleReports -Reports $reports

    $toUpdate = @()
    if ($mode -eq 'force') {
        $toUpdate = @($reports)
    }
    elseif ($mode -eq 'update') {
        $toUpdate = @($reports | Where-Object { $_.NeedsUpdate })
    }

    if ($mode -eq 'check') {
        Write-Log 'Проверка завершена, обновление не запускалось.'
        exit 0
    }

    if ($toUpdate.Count -eq 0) {
        Write-Log 'Обновлять нечего.'
        exit 0
    }

    Write-Host ''
    Write-Host 'Будут обновлены стеки:'
    $toUpdate | ForEach-Object { Write-Host ('  - {0}' -f $_.Name) }
    $answer = Read-Host 'Продолжить? [y/N]'
    if ($answer -notmatch '^(?i)y(es)?$') {
        Write-Log 'Обновление отменено пользователем.'
        exit 0
    }

    Invoke-StackUpdates -Reports $toUpdate
    Write-Log 'Готово.'
    exit 0
}
catch {
    Write-Log $_.Exception.Message -Level ERROR
    exit 1
}
finally {
    Close-StackUpdater
}
