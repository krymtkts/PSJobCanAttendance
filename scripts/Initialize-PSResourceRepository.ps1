# NOTE: Initialize the repository store before Set-PSResourceRepository tries to load it on a fresh runner.
Get-PSResourceRepository -Name PSGallery
Set-PSResourceRepository -Name PSGallery -Trusted -ApiVersion V2
Install-PSResource pslrm -Prerelease -Quiet -Reinstall -Scope CurrentUser
