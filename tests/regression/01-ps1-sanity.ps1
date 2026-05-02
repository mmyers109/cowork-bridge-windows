# 01-ps1-sanity.ps1 — verifies .ps1 dispatch path
# Expected: exit_code=0, exec_error=null
Write-Output "ps1 sanity check"
Write-Output ("Computer: " + $env:COMPUTERNAME)
exit 0
