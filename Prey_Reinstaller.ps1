Set-ExecutionPolicy -ExecutionPolicy Bypass -Scope Process -Force

#-----------------------------------------------------------------------------
# CONFIGURATION - Edit these values as needed
#-----------------------------------------------------------------------------

$FALLBACK_API_KEY = "0d7057488749faeb4beb853a"
$FORCE_API_KEY    = $false
$FORCE_REINSTALL  = $false

#-----------------------------------------------------------------------------
# SCRIPT VARIABLES
#-----------------------------------------------------------------------------

$logDir  = "C:\Windows\Temp\preyscript"
$logFile = "$logDir\reinstall.log"
$preyBin = "C:\Windows\Prey\current\bin\prey"
$preyDir = "C:\Windows\Prey"

#-----------------------------------------------------------------------------
# LOGGING
#-----------------------------------------------------------------------------

function Log-Message {
    param([string]$message, [string]$level = "INFO")
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $logEntry  = "[$timestamp] [$level] $message"
    switch ($level) {
        "ERROR"   { Write-Host $logEntry -ForegroundColor Red }
        "WARNING" { Write-Host $logEntry -ForegroundColor Yellow }
        default   { Write-Host $logEntry }
    }
    Add-Content -Path $logFile -Value $logEntry
}

#-----------------------------------------------------------------------------
# INITIALIZATION
#-----------------------------------------------------------------------------

# Check for administrator privileges
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "This script must be run as Administrator. Exiting." -ForegroundColor Red
    exit 1
}

# Validate API key is set
if ([string]::IsNullOrEmpty($FALLBACK_API_KEY)) {
    Write-Host "FALLBACK_API_KEY must be set. Exiting." -ForegroundColor Red
    exit 1
}

# Create log directory
if (-not (Test-Path $logDir)) {
    New-Item -Path $logDir -ItemType Directory -Force | Out-Null
}

# Start log
Set-Content -Path $logFile -Value "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] Starting Prey reinstallation process"

Log-Message "Configuration: FORCE_API_KEY=$FORCE_API_KEY | FORCE_REINSTALL=$FORCE_REINSTALL"

#-----------------------------------------------------------------------------
# REMOVE FENIX SCHEDULED TASK
#-----------------------------------------------------------------------------

Log-Message "Checking for Prey Fenix scheduled task..."
try {
    $task = Get-ScheduledTask -TaskName "Prey Fenix" -ErrorAction Stop
    Unregister-ScheduledTask -TaskName "Prey Fenix" -Confirm:$false
    Log-Message "Prey Fenix scheduled task removed."
} catch {
    Log-Message "Prey Fenix task not found or already removed. Continuing." "WARNING"
}

#-----------------------------------------------------------------------------
# RETRIEVE EXISTING DEVICE KEY AND API KEY
#-----------------------------------------------------------------------------

$device_key       = $null
$device_key_valid = $false
$current_api_key  = $null

if (Test-Path $preyBin) {
    # Get device key
    try {
        $raw = cmd /c "`"$preyBin`" config settings read control-panel.device_key" 2>$null
        $raw = ($raw | Select-Object -Last 1).Trim()
        if ($raw -match "^[a-fA-F0-9]{1,6}$") {
            $device_key       = $raw
            $device_key_valid = $true
            Log-Message "Device key retrieved: $device_key"
        } else {
            Log-Message "Device key not found or invalid. Raw output: $raw" "WARNING"
        }
    } catch {
        Log-Message "Error retrieving device key: $($_.Exception.Message)" "WARNING"
    }

    # Get API key
    try {
        $raw = cmd /c "`"$preyBin`" config settings read control-panel.api_key" 2>$null
        $raw = ($raw | Select-Object -Last 1).Trim()
        if ($raw -match "^[a-zA-Z0-9]+$") {
            $current_api_key = $raw
            Log-Message "API key retrieved: $current_api_key"
        } else {
            Log-Message "API key not found or invalid." "WARNING"
        }
    } catch {
        Log-Message "Error retrieving API key: $($_.Exception.Message)" "WARNING"
    }
} else {
    Log-Message "Prey binary not found. No existing keys to retrieve." "WARNING"
}

#-----------------------------------------------------------------------------
# DETERMINE WHICH API KEY TO USE
#-----------------------------------------------------------------------------

$use_device_key = $false

if ($FORCE_API_KEY) {
    $api_key_to_use = $FALLBACK_API_KEY
    Log-Message "FORCE_API_KEY enabled. Using FALLBACK_API_KEY."
} elseif (-not [string]::IsNullOrEmpty($current_api_key)) {
    $api_key_to_use = $current_api_key
    Log-Message "Using API key from current installation."
} else {
    $api_key_to_use  = $FALLBACK_API_KEY
    $current_api_key = $FALLBACK_API_KEY
    Log-Message "No existing API key found. Using FALLBACK_API_KEY."
}

# Determine whether to use device key
if ($device_key_valid) {
    if ($FORCE_API_KEY) {
        if ($current_api_key -eq $FALLBACK_API_KEY) {
            $use_device_key = $true
            Log-Message "API keys match. Will reinstall with existing device key."
        } else {
            Log-Message "API key mismatch. Installing with API key only." "WARNING"
        }
    } else {
        $use_device_key = $true
        Log-Message "Will reinstall with existing device key."
    }
}

#-----------------------------------------------------------------------------
# GET LATEST VERSION
#-----------------------------------------------------------------------------

Log-Message "Fetching latest Prey version..."
try {
    $latest_version = (Invoke-WebRequest -Uri "https://downloads.preyproject.com/prey-client-releases/node-client/latest.txt" -UseBasicParsing -TimeoutSec 30).Content.Trim()
    Log-Message "Latest version: $latest_version"
} catch {
    Log-Message "Failed to fetch latest version: $($_.Exception.Message)" "ERROR"
    exit 1
}

#-----------------------------------------------------------------------------
# VERIFY CREDENTIALS
#-----------------------------------------------------------------------------

$uri = $null
if (-not $FORCE_API_KEY -and $use_device_key) {
    $uri = "https://solid.preyproject.com/api/v2/devices/$device_key/verify.json"
} elseif (-not $FORCE_API_KEY -and -not $use_device_key) {
    $uri = "https://solid.preyproject.com/api/v2/profile.json?lang=en"
} else {
    Log-Message "Skipping credential verification (FORCE_API_KEY is enabled)." "INFO"
}

if ($uri) {
    try {
        $headers = @{
            "User-Agent"    = "Prey/$latest_version (Node v20.16.0 Windows 10.0.26100)"
            "Authorization" = "Basic $([Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$current_api_key`:x")))"
        }
        $response     = Invoke-WebRequest -Uri $uri -Headers $headers -Method Get -TimeoutSec 120
        $responseData = $response.Content | ConvertFrom-Json

        if ($responseData.result -eq "OK" -or $responseData.key -eq $current_api_key) {
            $api_key_to_use = $current_api_key
            Log-Message "Credentials verified. Using existing API key."
        } else {
            $api_key_to_use = $FALLBACK_API_KEY
            $use_device_key = $false
            Log-Message "Credentials invalid. Falling back to FALLBACK_API_KEY." "WARNING"
        }
    } catch {
        $api_key_to_use = $FALLBACK_API_KEY
        $use_device_key = $false
        Log-Message "Credential verification failed: $($_.Exception.Message). Using FALLBACK_API_KEY." "WARNING"
    }
}

#-----------------------------------------------------------------------------
# CHECK CURRENT VERSION
#-----------------------------------------------------------------------------

$current_version = $null
if (Test-Path $preyBin) {
    try {
        $raw = cmd /c "`"$preyBin`" --version" 2>$null
        $current_version = ($raw -replace '[^0-9.]', '').Trim()
        Log-Message "Current installed version: $current_version"
    } catch {
        Log-Message "Could not read current version: $($_.Exception.Message)" "WARNING"
    }
} else {
    Log-Message "No existing Prey installation found."
}

# Version check - skip reinstall if already current and FORCE_REINSTALL is false
if (-not $FORCE_REINSTALL -and -not [string]::IsNullOrEmpty($current_version)) {
    try {
        if ([Version]$current_version -ge [Version]$latest_version) {
            Log-Message "Current version ($current_version) is already up to date. Exiting."
            exit 0
        } else {
            Log-Message "Outdated version detected ($current_version). Proceeding with update to $latest_version."
        }
    } catch {
        Log-Message "Version comparison failed: $($_.Exception.Message). Proceeding with reinstall." "WARNING"
    }
}

#-----------------------------------------------------------------------------
# UNINSTALL EXISTING PREY
#-----------------------------------------------------------------------------

Log-Message "Uninstalling existing Prey installation..."
$uninstalled = $false

# Try registry-based uninstall first (faster and safer than Win32_Product)
try {
    $regPaths = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"
    )
    $preyApp = $regPaths | ForEach-Object {
        Get-ChildItem $_ -ErrorAction SilentlyContinue |
        Get-ItemProperty |
        Where-Object { $_.DisplayName -eq "Prey Anti-Theft" }
    } | Select-Object -First 1

    if ($preyApp -and $preyApp.UninstallString) {
        $uninstallCmd = $preyApp.UninstallString -replace "/I", "/X"
        if ($uninstallCmd -notmatch "/quiet|/qn|/q") {
            $uninstallCmd += " /quiet /norestart"
        }
        Log-Message "Running uninstall: $uninstallCmd"
        Start-Process "msiexec.exe" -ArgumentList ($uninstallCmd -replace "msiexec.exe\s*", "") -Wait -ErrorAction Stop
        $uninstalled = $true
        Log-Message "Uninstall completed via registry method."
    } else {
        Log-Message "Prey not found in registry. May not be installed." "WARNING"
    }
} catch {
    Log-Message "Registry uninstall failed: $($_.Exception.Message)" "WARNING"
}

# Fallback: stop services and kill processes
if (-not $uninstalled) {
    Log-Message "Using fallback uninstall method." "WARNING"

    try {
        $svc = Get-Service -Name "CronService" -ErrorAction Stop
        Set-Service -Name "CronService" -StartupType Disabled
        Stop-Service -Name "CronService" -Force -ErrorAction SilentlyContinue
        Log-Message "CronService stopped."
    } catch {
        Log-Message "CronService not found: $($_.Exception.Message)" "WARNING"
    }

    foreach ($proc in @("wpxsvc", "node")) {
        try {
            Stop-Process -Name $proc -Force -ErrorAction Stop
            Log-Message "Killed process: $proc"
        } catch {
            Log-Message "Process $proc not running or could not be killed." "WARNING"
        }
    }

    try {
        $svc = Get-WmiObject -Class Win32_Service -Filter "Name='CronService'" -ErrorAction Stop
        if ($svc) {
            $svc.Delete() | Out-Null
            Log-Message "CronService deleted."
        }
    } catch {
        Log-Message "Could not delete CronService: $($_.Exception.Message)" "WARNING"
    }
}

#-----------------------------------------------------------------------------
# CLEAN UP PREY FOLDER
#-----------------------------------------------------------------------------

Log-Message "Removing Prey folder..."
if (Test-Path $preyDir) {
    try {
        Get-ChildItem -Path $preyDir -Recurse -ErrorAction SilentlyContinue | Remove-Item -Force -Recurse -ErrorAction SilentlyContinue
        Remove-Item -Path $preyDir -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path $preyDir) {
            Log-Message "Prey folder could not be fully removed. Some files may be locked." "WARNING"
        } else {
            Log-Message "Prey folder removed successfully."
        }
    } catch {
        Log-Message "Error removing Prey folder: $($_.Exception.Message)" "WARNING"
    }
}

#-----------------------------------------------------------------------------
# DOWNLOAD INSTALLER
#-----------------------------------------------------------------------------

$arch_version   = if ($env:PROCESSOR_ARCHITECTURE -eq "AMD64") { "x64" } else { "x86" }
$msi_filename   = "prey-windows-$latest_version-$arch_version.msi"
$download_url   = "https://downloads.preyproject.com/prey-client-releases/node-client/$latest_version/$msi_filename"
$output_filepath = Join-Path "C:\Windows\Temp" $msi_filename

Log-Message "Downloading $msi_filename from $download_url"
try {
    Invoke-WebRequest -Uri $download_url -OutFile $output_filepath -UseBasicParsing -TimeoutSec 120
    if (-not (Test-Path $output_filepath) -or (Get-Item $output_filepath).Length -eq 0) {
        Log-Message "Download failed or file is empty." "ERROR"
        exit 1
    }
    Log-Message "Download complete: $output_filepath"
} catch {
    Log-Message "Download failed: $($_.Exception.Message)" "ERROR"
    exit 1
}

#-----------------------------------------------------------------------------
# INSTALL PREY
#-----------------------------------------------------------------------------

Log-Message "Installing Prey $latest_version..."
try {
    if ($use_device_key) {
        Log-Message "Installing with device key and API key."
        $installArgs = "/i `"$output_filepath`" /q /lv `"$logDir\installer.log`" AGREETOLICENSE=yes DEVICE_KEY=`"$device_key`" API_KEY=`"$api_key_to_use`""
    } else {
        Log-Message "Installing with API key only."
        $installArgs = "/i `"$output_filepath`" /q /lv `"$logDir\installer.log`" AGREETOLICENSE=yes API_KEY=`"$api_key_to_use`""
    }

    $process  = Start-Process msiexec.exe -ArgumentList $installArgs -Wait -PassThru
    $exitCode = $process.ExitCode

    if ($exitCode -eq 0) {
        Log-Message "Installation completed successfully (exit code: $exitCode)."
    } else {
        Log-Message "Installation exited with code: $exitCode" "WARNING"
    }
} catch {
    Log-Message "Installation error: $($_.Exception.Message)" "ERROR"
    exit 1
}

#-----------------------------------------------------------------------------
# VERIFY INSTALLATION
#-----------------------------------------------------------------------------

Log-Message "Verifying installation..."
if (Test-Path $preyBin) {
    Log-Message "Prey binary found. Installation successful."

    try {
        $installed_version = (cmd /c "`"$preyBin`" --version" 2>$null | Select-Object -Last 1).Trim()
        Log-Message "Installed version: $installed_version"
        if ($installed_version -ne $latest_version) {
            Log-Message "Version mismatch: expected $latest_version, got $installed_version" "WARNING"
        }
    } catch {
        Log-Message "Could not verify installed version: $($_.Exception.Message)" "WARNING"
    }

    try {
        $svc = Get-Service -Name "CronService" -ErrorAction Stop
        Log-Message "CronService status: $($svc.Status)"
        if ($svc.Status -ne "Running") {
            Log-Message "CronService is not running." "WARNING"
        }
    } catch {
        Log-Message "CronService check failed: $($_.Exception.Message)" "ERROR"
    }

    try {
        $proc = Get-Process -Name "wpxsvc" -ErrorAction Stop
        Log-Message "wpxsvc.exe is running (PID: $($proc.Id))."
    } catch {
        Log-Message "wpxsvc.exe is not running." "WARNING"
    }

} else {
    Log-Message "Prey binary not found after install. Installation may have failed." "ERROR"

    if (Test-Path "$logDir\installer.log") {
        $errors = Get-Content "$logDir\installer.log" | Select-String -Pattern "Error|failed|failure" -CaseSensitive:$false
        foreach ($line in $errors) { Log-Message "  $line" "ERROR" }
    }
    exit 1
}

#-----------------------------------------------------------------------------
# CLEAN UP AND FINALIZE
#-----------------------------------------------------------------------------

# Remove downloaded MSI
try {
    if (Test-Path $output_filepath) {
        Remove-Item -Path $output_filepath -Force
        Log-Message "Installer file cleaned up."
    }
} catch {
    Log-Message "Could not remove installer file: $($_.Exception.Message)" "WARNING"
}

# Copy logs to Prey folder
try {
    if (Test-Path "$logDir\installer.log") {
        Copy-Item "$logDir\installer.log" "$preyDir\msi_install.log" -Force
    }
} catch {
    Log-Message "Could not copy installer log: $($_.Exception.Message)" "WARNING"
}

# Summary
Log-Message "--- Installation Summary ---"
try {
    $v = (cmd /c "`"$preyBin`" --version" 2>$null | Select-Object -Last 1).Trim()
    Log-Message "  Prey Agent Version: $v"
} catch {
    Log-Message "  Could not determine Prey Agent version." "WARNING"
}

try {
    if (Test-Path "$preyDir\wpxsvc.exe") {
        $v = (cmd /c "`"$preyDir\wpxsvc.exe`" -winsvc=version" 2>$null | Select-Object -Last 1).Trim()
        Log-Message "  wpxsvc.exe Version: $v"
    } else {
        Log-Message "  wpxsvc.exe not found." "WARNING"
    }
} catch {
    Log-Message "  Could not determine wpxsvc version." "WARNING"
}

# Copy final log
try {
    Copy-Item $logFile "$preyDir\reinstall.log" -Force
} catch {
    Log-Message "Could not copy reinstall log to Prey folder." "WARNING"
}

Log-Message "Script completed successfully."
exit 0
