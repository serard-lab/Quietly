#requires -Version 7.7
Set-StrictMode -Version Latest
function ConvertTo-QuietLfText {
    <#
    .SYNOPSIS
    Normalizes CRLF and lone CR line endings to LF, leaving every other character unchanged.
    .DESCRIPTION
    The one line-ending rule of the repository's generated text, receipts and rewritten sources. Unlike
    String.ReplaceLineEndings, it keeps form feeds, NEL (U+0085) and the Unicode line/paragraph separators
    (U+2028, U+2029), which are content in licenses, Markdown or user-supplied bodies. A null input reads as an
    empty string.
    .PARAMETER Text
    Text to normalize.
    .OUTPUTS
    The normalized string.
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][AllowNull()][string]$Text)
    $Text.Replace("`r`n", "`n").Replace("`r", "`n")
}

Export-ModuleMember -Function 'ConvertTo-QuietLfText'
