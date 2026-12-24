function Get-HtmlForm {
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string] $Content,

        [string] $Id,
        [switch] $CaseSensitive
    )

    # Without an ID the caller needs all inputs on the page, regardless of form.
    $form = $null
    if (!$Id) {
        $form = @{ Inputs = [Collections.Generic.List[string]]::new() }
    }
    foreach ($token in $script:HtmlFormTag.Matches($Content)) {
        $tag = $token.Groups['tag'].Value
        if ($tag -eq 'input' -and $form -and !$token.Groups['end'].Length) {
            $form.Inputs.Add($token.Value)
        }
        if (!$Id -or $tag -ne 'form') {
            continue
        }
        if ($token.Groups['end'].Length) {
            if ($form) {
                $form
                $form = $null
            }
            continue
        }
        if ($form) {
            throw "Unclosed HTML form: $Id."
        }
        $actual = Get-HtmlAttribute $token.Value id
        if ($actual -ceq $Id -or (!$CaseSensitive -and $actual -eq $Id)) {
            $form = @{ Tag = $token.Value; Inputs = [Collections.Generic.List[string]]::new() }
        }
    }
    if (!$Id) {
        return $form
    }
    if ($form) {
        throw "Unclosed HTML form: $Id."
    }
}

function Get-HtmlFieldValue {
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]] $Inputs,

        [Parameter(Mandatory)]
        [string[]] $Names,

        [Parameter(Mandatory)]
        [string] $Description,

        [switch] $CaseSensitive
    )

    $fields = @{}
    foreach ($tag in $Inputs) {
        $name = Get-HtmlAttribute $tag name
        if ($name -cnotin $Names -and ($CaseSensitive -or $name -notin $Names)) {
            continue
        }
        if ($fields.ContainsKey($name)) {
            throw "Ambiguous $Description."
        }
        $fields[$name] = Get-HtmlAttribute $tag value
    }
    $Names | ForEach-Object {
        if ([string]::IsNullOrWhiteSpace($fields[$_])) {
            throw "Missing or empty $Description."
        }
    }
    return $fields
}

function Get-HtmlAttribute {
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\S')]
        [string]
        $Tag,

        [Parameter(Mandatory)]
        [ValidatePattern('^[\w:-]+\z')]
        [string]
        $Name
    )

    # JobCan can omit separators between attributes. Keep the first matching value.
    foreach ($attribute in $script:HtmlAttribute.Matches($Tag)) {
        if ($attribute.Groups[1].Value -eq $Name) {
            return [Net.WebUtility]::HtmlDecode($attribute.Groups['value'].Value)
        }
    }
}

function Find-HtmlRegion {
    [OutputType([HtmlRegion])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\S')]
        [string]
        $Content,

        [Parameter(Mandatory)]
        [ValidatePattern('^[a-z][\w:-]*\z')]
        [string]
        $Tag,

        [Parameter(Mandatory)]
        [ValidatePattern('^\S+\z')]
        [string]
        $Id,

        [switch]
        $RequireUnique
    )

    $tokens = $script:HtmlTag.Matches($Content)
    $first = $depth = $index = 0
    foreach ($token in $tokens) {
        $index++
        if ($token.Groups['tag'].Value -ne $Tag) {
            continue
        }
        if ($token.Groups['end'].Length) {
            if (!$depth) {
                continue
            }
            $depth--
            if ($depth) {
                continue
            }
            $last = $index - 1
            # Only a literal or entity-encoded ID can introduce another match.
            if (!$RequireUnique -or ($Content.IndexOf($Id, $token.Index, [StringComparison]::Ordinal) -lt 0 -and
                    $Content.IndexOf('&', $token.Index) -lt 0)) {
                break
            }
            continue
        }

        if ($depth) {
            $depth++
            if (!$RequireUnique) {
                continue
            }
        }
        if (!$token.Value.Contains($Id) -and !$token.Value.Contains('&')) {
            continue
        }
        if ((Get-HtmlAttribute -Tag $token.Value -Name id) -ceq $Id) {
            if ($first) {
                throw "Ambiguous HTML region: $Id."
            }
            $first = $index
            $depth = 1
        }
    }
    if (!$first -or $depth) {
        throw "Missing or incomplete HTML region: $Id."
    }
    return [HtmlRegion]::new($Content, $tokens, $first, $last)
}

function Get-HtmlTableTokenStream {
    [OutputType([System.Text.RegularExpressions.Match[]])]
    param(
        [Parameter(Mandatory)]
        [HtmlRegion]
        $Region
    )

    # Validate a single flat table before interpreting its cells.
    $stack = [Collections.Generic.Stack[string]]::new()
    $tokens = [Collections.Generic.List[System.Text.RegularExpressions.Match]]::new()
    $seen = $false
    $expectedCell = 'th'
    $parents = @{
        thead = 'table'
        tbody = 'table'
        tr = 'table', 'thead', 'tbody'
        th = 'tr'
        td = 'tr'
    }
    for ($i = $Region.First; $i -lt $Region.Limit; $i++) {
        $token = $Region.Tokens[$i]
        $name = $token.Groups['tag'].Value
        if ($name -eq 's') {
            $tokens.Add($token)
            continue
        }
        if ($name -notin 'table', 'thead', 'tbody', 'tr', 'th', 'td') {
            continue
        }
        if ($token.Groups['end'].Length) {
            if (!$stack.Count -or $stack.Pop() -ne $name) {
                throw 'Mismatched table tags.'
            }
            if ($name -eq 'tr') {
                $expectedCell = 'td'
            }
        }
        else {
            if ($name -eq 'table') {
                if ($seen) {
                    throw 'Unexpected second or nested table.'
                }
                $seen = $true
            }
            elseif (!$stack.Count -or $stack.Peek() -notin $parents[$name]) {
                throw "Unexpected table element: $name."
            }
            elseif ($name -in 'th', 'td' -and $name -ne $expectedCell) {
                throw 'Unexpected table cell.'
            }
            $stack.Push($name)
        }
        # Only row boundaries and cell markup are needed after validation.
        if ($name -in 'th', 'td' -or ($name -eq 'tr' -and $token.Groups['end'].Length)) {
            $tokens.Add($token)
        }
    }
    if ($stack.Count) {
        throw 'Missing or incomplete table rows.'
    }
    return , $tokens.ToArray()
}

function Read-HtmlTable {
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [HtmlRegion]
        $Region,

        [Parameter(Mandatory)]
        [ValidatePattern('\S')]
        [string[]]
        $Headers,
        [string] $MarkupColumn
    )

    $columns = @{}
    $rows = [Collections.Generic.List[hashtable]]::new()
    $row = @{}
    $index = $width = 0
    foreach ($token in (Get-HtmlTableTokenStream -Region $Region)) {
        $name = $token.Groups['tag'].Value
        if ($name -eq 's') {
            $hasStrike = $true
            continue
        }
        if (!$token.Groups['end'].Length) {
            $hasStrike = $false
            $offset = $token.Index + $token.Length
            continue
        }
        if ($name -eq 'tr') {
            if (!$width) {
                if ($columns.Count -ne $Headers.Count) {
                    throw 'Missing table headings.'
                }
                $width = $index
            }
            elseif ($width -ne $index) {
                throw 'Unexpected table column count.'
            }
            else {
                $rows.Add($row)
            }
            $index = 0
            $row = @{}
            continue
        }

        # Count every column, but only decode cells that the caller requested.
        $column = $index
        $index++
        if ($width -and !$columns.ContainsKey($column)) {
            continue
        }
        $raw = $Region.Content.Substring($offset, $token.Index - $offset)
        $text = [Net.WebUtility]::HtmlDecode($script:HtmlTag.Replace($raw, '')).Trim()
        if (!$width) {
            $label = $text -replace '\s', ''
            if ($label -in $Headers) {
                if ($columns.ContainsValue($label)) {
                    throw 'Duplicate table heading.'
                }
                $columns[$column] = $label
            }
        }
        else {
            $row[$columns[$column]] = @{
                Text = $text
                HasStrike = $hasStrike
                IsFullyStruck = $hasStrike -and $raw -match '^\s*<s>[^<>&]+</s>\s*(?:<br\s*/?>)?\s*$'
            }
            if ($columns[$column] -eq $MarkupColumn) {
                $row[$MarkupColumn].Markup = $raw
            }
        }
    }
    if (!$rows.Count) {
        throw 'Missing or incomplete table rows.'
    }
    return $rows
}
