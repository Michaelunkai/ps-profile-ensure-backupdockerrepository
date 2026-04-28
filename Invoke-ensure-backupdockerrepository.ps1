$__extractedFunctionName = 'Ensure-BackupDockerRepository'
$__extractedCommandName = 'Ensure-BackupDockerRepository'
$__extractedScriptPath = $PSCommandPath
$__extractedArgs = @($args)
if ($__extractedArgs -contains '-SelfTest') {
    [pscustomobject]@{
        Function = $__extractedFunctionName
        Command = $__extractedCommandName
        Script = $__extractedScriptPath
        Exists = [bool](Test-Path -LiteralPath $__extractedScriptPath)
        Mode = 'SelfTest'
    } | ConvertTo-Json -Compress
    return
}

function Ensure-BackupDockerRepository {
    [CmdletBinding(DefaultParameterSetName = 'Path')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Path')]
        [string]$Path,

        [Parameter(Mandatory, ParameterSetName = 'Name')]
        [string]$Name
    )

    Initialize-BackupDockerEnvironment

    $repository = if ($PSCmdlet.ParameterSetName -eq 'Path') {
        Get-BackupDockerRepository -Path $Path
    } else {
        Get-BackupDockerRepository -Name $Name
    }
    $repoSlug = if ($PSCmdlet.ParameterSetName -eq 'Path') {
        Get-BackupDockerRepoSlug -Path $Path
    } else {
        Get-BackupDockerRepoSlug -Name $Name
    }

    $jwtToken = Get-BackupDockerHubJwtToken
    if (-not $jwtToken) {
        Write-Warning "Docker Hub auth token unavailable. Docker may auto-create $repository on push if namespace defaults allow it."
        return $repository
    }

    $headers = @{ Authorization = "JWT $jwtToken" }
    try {
        if (Test-BackupDockerRepositoryExists -RepoSlug $repoSlug -Headers $headers) {
            return $repository
        }
    } catch {
        Write-Warning "Docker Hub repo lookup for $repository failed before create attempt: $($_.Exception.Message)"
    }

    $createBody = @{
        name = $repoSlug
        is_private = ($script:BackupDockerAutoCreateVisibility -eq 'private')
    } | ConvertTo-Json

    $createUri = "$script:BackupDockerHubBaseUri/v2/namespaces/$script:BackupDockerNamespace/repositories/"
    $retryableStatusCodes = @(408, 429, 500, 502, 503, 504)

    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            $null = Invoke-RestMethod -Method Post -Uri $createUri -Headers $headers -ContentType 'application/json' -Body $createBody -ErrorAction Stop
            Write-Host "   [OK] Docker Hub repo created: $repository ($script:BackupDockerAutoCreateVisibility)" -ForegroundColor Green
            return $repository
        } catch {
            $statusCode = Get-BackupDockerHubErrorStatusCode -ErrorRecord $_
            $responseText = Get-BackupDockerHubErrorResponseText -ErrorRecord $_

            if ($statusCode -eq 409) {
                return $repository
            }

            $repoExistsAfterFailure = $false
            try {
                $repoExistsAfterFailure = Test-BackupDockerRepositoryExists -RepoSlug $repoSlug -Headers $headers
            } catch {
                Write-Warning "Docker Hub repo re-check for $repository failed after attempt ${attempt}: $($_.Exception.Message)"
            }

            if ($repoExistsAfterFailure) {
                Write-Warning "Docker Hub create call for $repository returned a transient failure, but the repo now exists. Continuing."
                return $repository
            }

            $isRetryable = (-not $statusCode) -or ($retryableStatusCodes -contains $statusCode)
            if ($isRetryable -and $attempt -lt 3) {
                $statusLabel = if ($statusCode) { $statusCode } else { 'no-status' }
                Write-Warning "Docker Hub repo create attempt ${attempt}/3 for $repository failed with $statusLabel. Retrying."
                Start-Sleep -Seconds ([Math]::Min(6, $attempt * 2))
                continue
            }

            $message = "Failed to auto-create Docker Hub repo $repository"
            if ($responseText) {
                $message = "$message. Docker Hub response: $responseText"
            } elseif ($statusCode) {
                $message = "$message. HTTP status: $statusCode"
            } else {
                $message = "$message. Error: $($_.Exception.Message)"
            }
            throw $message
        }
    }

    return $repository
}

& $__extractedCommandName @__extractedArgs