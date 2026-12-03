#Requires -Version 7.0
[CmdletBinding()]
param(
    [string] $KeystorePath = (Join-Path $env:LOCALAPPDATA 'PlateCheckSigning\plate-check.p12')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = 'yas369/food-tracker'
$environmentName = 'android-signing'
$alias = 'platecheck3'
$restrictedBranches = @('dot/plate-check-signing', 'main')
$endpoint = "repos/$repo/environments/$environmentName"
$gh = (Get-Command gh -CommandType Application).Source
$keytool = (Get-Command keytool -CommandType Application).Source

function Invoke-Gh {
    $output = & $gh @args
    if ($LASTEXITCODE -ne 0) { throw 'GitHub CLI command failed; review the error above.' }
    return $output
}

function Set-PrivateSecret {
    param([string] $Name, [string] $Value)
    # Keep the value off command arguments and out of the console.
    $psi = [System.Diagnostics.ProcessStartInfo]::new($gh)
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.StandardInputEncoding = [System.Text.UTF8Encoding]::new($false)
    foreach ($arg in @('secret', 'set', $Name, '--app', 'actions', '--env', $environmentName, '--repo', $repo)) {
        $psi.ArgumentList.Add($arg)
    }
    $process = [System.Diagnostics.Process]::Start($psi)
    try {
        $process.StandardInput.Write($Value)
        $process.StandardInput.Close()
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw "Could not set GitHub Actions secret $Name." }
    } finally {
        $process.Dispose()
    }
}

Invoke-Gh auth status --hostname github.com | Out-Null
if ((Invoke-Gh api "repos/$repo" --jq '.permissions.admin') -ne 'true') {
    throw 'Authenticate gh as a repository administrator before continuing.'
}

$current = & $gh api $endpoint 2>$null
if ($LASTEXITCODE -ne 0) {
    # List first so we do not replace anything after an API/permission error.
    $names = @(Invoke-Gh api "repos/$repo/environments" --paginate --jq '.environments[].name')
    if ($names -contains $environmentName) { throw 'Could not inspect the existing signing environment.' }
    Invoke-Gh api --method PUT $endpoint -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true' | Out-Null
    foreach ($branch in $restrictedBranches) {
        Invoke-Gh api --method POST "$endpoint/deployment-branch-policies" -f "name=$branch" -f 'type=branch' | Out-Null
    }
    $current = Invoke-Gh api $endpoint
}
$settings = ($current -join [Environment]::NewLine) | ConvertFrom-Json
$policy = $settings.deployment_branch_policy
if ($null -eq $policy -or !$policy.custom_branch_policies -or $policy.protected_branches) {
    throw 'Configure the android-signing environment to use selected branches before adding secrets.'
}
$rules = ((Invoke-Gh api "$endpoint/deployment-branch-policies?per_page=100") -join [Environment]::NewLine) | ConvertFrom-Json
$names = @($rules.branch_policies | ForEach-Object { $_.name })
if ($rules.total_count -ne $restrictedBranches.Count -or @($rules.branch_policies | Where-Object { $_.type -ne 'branch' }).Count -ne 0 -or
    @($restrictedBranches | Where-Object { $_ -notin $names }).Count -ne 0) {
    throw 'Only the exact main and dot/plate-check-signing branches may read the signing environment.'
}

# The signing key must not live inside a Git checkout.
$KeystorePath = [IO.Path]::GetFullPath($KeystorePath)
$keyParent = Split-Path -Parent $KeystorePath
[IO.Directory]::CreateDirectory($keyParent) | Out-Null
$cursor = [IO.DirectoryInfo]::new($keyParent)
while ($null -ne $cursor) {
    if (Test-Path -LiteralPath (Join-Path $cursor.FullName '.git')) {
        throw 'Choose a keystore location outside any Git checkout.'
    }
    $cursor = $cursor.Parent
}

$existingFingerprint = & $gh variable get ANDROID_CERT_SHA256 --env $environmentName --repo $repo 2>$null
if ($LASTEXITCODE -ne 0) { $existingFingerprint = $null }
$existingSecretNames = @(Invoke-Gh secret list --env $environmentName --repo $repo --json name --jq '.[].name')
if (!$existingFingerprint -and ($existingSecretNames -contains 'ANDROID_KEYSTORE_B64' -or $existingSecretNames -contains 'ANDROID_KEYSTORE_PASSWORD')) {
    throw 'Existing signing secrets have no fingerprint. Do not overwrite them; verify the existing key first.'
}
if ($existingFingerprint -and !(Test-Path -LiteralPath $KeystorePath)) {
    throw 'This environment already uses a key. Restore its existing keystore or point -KeystorePath to it.'
}

$secure = Read-Host 'Keystore password (save a strong, unique password in your password manager)' -AsSecureString
if ($secure.Length -lt 20) { throw 'Use a password of at least 20 characters.' }
$certificate = [IO.Path]::GetTempFileName()
try {
    $env:PLATE_CHECK_SETUP_PASSWORD = [System.Net.NetworkCredential]::new('', $secure).Password
    if (!(Test-Path -LiteralPath $KeystorePath)) {
        & $keytool -genkeypair -keystore $KeystorePath -storetype PKCS12 -alias $alias -keyalg RSA -keysize 3072 -validity 10000 -dname 'CN=Plate Check' '-storepass:env' PLATE_CHECK_SETUP_PASSWORD
        if ($LASTEXITCODE -ne 0) { throw 'Key generation failed; no GitHub secrets were changed.' }
    }
    & $keytool -exportcert -keystore $KeystorePath -storetype PKCS12 -alias $alias -file $certificate '-storepass:env' PLATE_CHECK_SETUP_PASSWORD
    if ($LASTEXITCODE -ne 0) { throw 'Cannot read the certificate; check the keystore and password.' }
    $fingerprint = (Get-FileHash -Algorithm SHA256 -LiteralPath $certificate).Hash.ToLowerInvariant()
    if ($existingFingerprint -and (($existingFingerprint -replace '[:\s]', '').ToLowerInvariant() -ne $fingerprint)) {
        throw 'This keystore does not match the enrolled certificate; no GitHub signing values were changed.'
    }

    Invoke-Gh variable set ANDROID_CERT_SHA256 --env $environmentName --repo $repo --body $fingerprint | Out-Null
    Invoke-Gh variable set ANDROID_KEY_ALIAS --env $environmentName --repo $repo --body $alias | Out-Null
    Set-PrivateSecret 'ANDROID_KEYSTORE_B64' ([Convert]::ToBase64String([IO.File]::ReadAllBytes($KeystorePath)))
    Set-PrivateSecret 'ANDROID_KEYSTORE_PASSWORD' $env:PLATE_CHECK_SETUP_PASSWORD
    Write-Host "Signing credentials added securely. Public certificate SHA-256: $fingerprint"
    Write-Host "Keep your encrypted keystore backup and password safe: $KeystorePath"
} finally {
    Remove-Item Env:PLATE_CHECK_SETUP_PASSWORD -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $certificate -ErrorAction SilentlyContinue
    $secure.Dispose()
}
