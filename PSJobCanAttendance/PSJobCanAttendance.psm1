# The location of the file that we'll store the Access Token SecureString
# which cannot/should not roam with the user.
[string] $script:JCCredentialPath = [System.IO.Path]::Combine(
    [System.Environment]::GetFolderPath('LocalApplicationData'),
    'krymtkts',
    'PSJobCanAttendance',
    'credential')

$script:LocaleEN = New-Object System.Globalization.CultureInfo('en-US') #English (US) Locale

class JCCredentialStore {
    [string] $EmailOrStaffCode
    [SecureString] $Password
    JCCredentialStore(
        [string] $EmailOrStaffCode,
        [SecureString] $Password
    ) {
        $this.EmailOrStaffCode = $EmailOrStaffCode
        $this.Password = $Password
    }
}

$script:JCCredential = $null
$script:MySession = $null

class AttendanceRecord {
    [datetime] $Date
    [string] $Start
    [string] $End
    [string] $Status
}

class AttendanceSheetRow {
    [Collections.Generic.List[string]] $Cells = [Collections.Generic.List[string]]::new()
    [bool] $HasHeading
}

class PunchHistoryRow {
    [string] $Event
    [string] $Time
    [string] $Status
    [string] $Actions
    [bool] $HasStrike
    [bool] $IsFullyStruck

    [bool] IsDeleted() {
        return !$this.Event -and $this.IsFullyStruck -and $this.Status -in '-', '削除済み'
    }
}

class HtmlRegion {
    [string] $Content
    [string] $Inner
    [System.Text.RegularExpressions.MatchCollection] $Tokens
    [int] $First
    [int] $Limit

    HtmlRegion([string] $source, [System.Text.RegularExpressions.MatchCollection] $sourceTokens, [int] $begin, [int] $end) {
        $this.Content = $source
        $this.Tokens = $sourceTokens
        $this.First = $begin
        $this.Limit = $end
        $opening = $sourceTokens[$begin - 1]
        $offset = $opening.Index + $opening.Length
        $this.Inner = $source.Substring($offset, $sourceTokens[$end].Index - $offset).Trim()
    }
}

# Bind each list to this module's row type even after importing another copy.
$script:AttendanceSheetRowListType = [Collections.Generic.List`1].MakeGenericType([AttendanceSheetRow])
$script:PunchHistoryRowListType = [Collections.Generic.List`1].MakeGenericType([PunchHistoryRow])

$script:HtmlAttribute = [regex]::new('(?s)([\w:-]+)\s*=\s*(?:"(?<value>[^"]*)"|''(?<value>[^'']*)''|(?<value>[^\s>]+))')
& {
    # Consume quoted attributes as a unit, including adjacent attributes without whitespace.
    $tagTail = '(?=[\s/>])(?:(?>[^<>"'']+)|"[^"]*"|''[^'']*'')*>'
    # Bound individual regex searches on malformed input, not the total page processing time.
    $limit = [timespan]::FromSeconds(2)
    $tag = '(?is)<!--.*?-->|<(script|style)' + $tagTail + '.*?</\1\s*>|<(?<end>/?)(?<tag>[a-z][\w:-]*)' + $tagTail
    $script:HtmlTag = [regex]::new($tag, [Text.RegularExpressions.RegexOptions]::None, $limit)

    # NOTE: Keep only the structure and links needed by the monthly sheet.
    $keep = '(?<keep>(?:</?(?:table|tr|th|td|tfoot)|<a)' + $tagTail + ')'
    $script:SheetFilter = [regex]::new('(?is)' + $keep + '|' + $tag, [Text.RegularExpressions.RegexOptions]::None, $limit)

    # Skip runs of unrelated markup without treating quoted inputs as fields.
    $other = '(?:</?(?!(?:form|input|style|script)(?=[\s/>]))[a-z][\w:-]*' + $tagTail + '[^<]*)+'
    $script:HtmlFormTag = [regex]::new('(?is)' + $other + '|' + $tag, [Text.RegularExpressions.RegexOptions]::None, $limit)
}

function Write-JobCanMessage {
    param(
        [Parameter(Mandatory)]
        [string] $Message,
        [switch] $Quiet
    )

    if (-not $Quiet) {
        Write-Host $Message
    }
}

function Get-DateForDisplay {
    [CmdletBinding()]
    param (
        [Parameter(HelpMessage = 'The value of date time to format.')]
        [DateTime]
        $Date = (Get-Date)
    )

    $Date.ToString('yyyy-MM-dd(ddd) HH:mm:ss K', $script:LocaleEN)
}

. "$PSScriptRoot/Private/HtmlParser.ps1"
. "$PSScriptRoot/Private/Authentication.ps1"
. "$PSScriptRoot/Private/Attendance.ps1"
. "$PSScriptRoot/Private/TimeRecord.ps1"
. "$PSScriptRoot/Private/WorkdayRecord.ps1"
. "$PSScriptRoot/Public/Commands.ps1"
