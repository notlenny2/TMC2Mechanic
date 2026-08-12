# TMC2 Mechanic - AI escalation (second opinion from Claude).
# Only invoked when the local engine finds nothing conclusive, or the tech asks.
# Everything sent is pre-scrubbed by Scrubber.ps1. Attended runs show the exact
# payload for approval first; unattended runs require the explicit -AllowAI switch.

function Build-AiPayloadText {
    # Assembles the human-readable evidence bundle that will be sent (scrubbed).
    param(
        [string]$Complaint,
        [Parameter(Mandatory)]$Findings,
        $Timeline,
        [Parameter(Mandatory)]$ScrubMap
    )
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("TECH-REPORTED PROBLEM:")
    [void]$sb.AppendLine($Complaint)
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("LOCAL DIAGNOSTIC FINDINGS:")
    foreach ($fi in $Findings) {
        [void]$sb.AppendLine(("[{0}] ({1}) {2}" -f $fi.Severity, $fi.Area, $fi.Title))
        if ($fi.Detail) {
            $d = $fi.Detail
            if ($d.Length -gt 1200) { $d = $d.Substring(0, 1200) + '...' }
            [void]$sb.AppendLine($d)
        }
        [void]$sb.AppendLine("")
    }
    if ($Timeline -and $Timeline.Count -gt 0) {
        [void]$sb.AppendLine("EVENT TIMELINE (newest first, max 60):")
        foreach ($t in ($Timeline | Sort-Object Time -Descending | Select-Object -First 60)) {
            [void]$sb.AppendLine(("{0:yyyy-MM-dd HH:mm:ss}  [{1}] {2}" -f $t.Time, $t.Kind, $t.Label))
        }
    }
    return (Invoke-Scrub -Text $sb.ToString() -ScrubMap $ScrubMap)
}

function Invoke-AiEscalation {
    # Sends the scrubbed evidence to Claude and returns a structured verdict.
    # Returns $null on any failure (caller falls back to local-only results).
    param(
        [Parameter(Mandatory)][string]$ScrubbedPayload,
        [Parameter(Mandatory)][string]$ApiKey,
        [string]$Model = 'claude-opus-5',
        [int]$MaxTokens = 8000
    )
    Write-MechLog ("AI escalation: sending {0} characters of scrubbed evidence to {1}" -f $ScrubbedPayload.Length, $Model)

    $systemPrompt = @'
You are the escalation brain inside TMC2 Mechanic, a read-only Windows diagnostic tool used by MSP technicians standing at a customer machine. You receive a technician's problem description plus scrubbed diagnostic findings and an event timeline gathered from the machine's system logs. Personal identifiers were removed before sending; tokens like USER_1 or THIS-MACHINE are placeholders.

Your job is diagnosis only: name the most likely root cause and what the technician should check or try next. Never suggest the tool itself perform fixes. Be concrete and practical; the reader is an experienced technician. If the evidence is genuinely inconclusive, say so plainly and list what additional evidence would settle it.
'@

    $schema = @{
        type = 'object'
        additionalProperties = $false
        required = @('verdict','explanation','likely_causes','next_steps','confidence')
        properties = @{
            verdict = @{ type = 'string'; description = 'One-sentence plain-language diagnosis, the headline the tech reads first.' }
            explanation = @{ type = 'string'; description = 'The reasoning connecting the evidence to the verdict, a short paragraph.' }
            likely_causes = @{ type = 'array'; items = @{ type = 'string' }; description = 'Ranked candidate root causes, most likely first.' }
            next_steps = @{ type = 'array'; items = @{ type = 'string' }; description = 'Concrete ordered checks or actions for the technician.' }
            confidence = @{ type = 'string'; enum = @('high','medium','low') }
        }
    }

    $body = @{
        model = $Model
        max_tokens = $MaxTokens
        system = $systemPrompt
        output_config = @{ format = @{ type = 'json_schema'; schema = $schema } }
        messages = @(
            @{ role = 'user'; content = $ScrubbedPayload }
        )
    } | ConvertTo-Json -Depth 12

    $headers = @{
        'x-api-key'         = $ApiKey
        'anthropic-version' = '2023-06-01'
        'content-type'      = 'application/json'
    }

    try {
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
        $response = Invoke-RestMethod -Method Post -Uri 'https://api.anthropic.com/v1/messages' -Headers $headers -Body $body -TimeoutSec 600 -ErrorAction Stop
    } catch {
        $msg = $_.Exception.Message
        try {
            if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $msg = $_.ErrorDetails.Message }
        } catch { }
        Write-MechLog ("AI escalation failed: " + $msg)
        return [pscustomobject]@{ Success = $false; Error = $msg }
    }

    if ($response.stop_reason -eq 'refusal') {
        Write-MechLog 'AI escalation: the model declined this request (refusal stop reason).'
        return [pscustomobject]@{ Success = $false; Error = 'The AI declined to analyze this request. Proceed with the local findings.' }
    }

    $text = $null
    foreach ($block in $response.content) {
        if ($block.type -eq 'text' -and $block.text) { $text = $block.text; break }
    }
    if (-not $text) {
        Write-MechLog 'AI escalation: response contained no text block.'
        return [pscustomobject]@{ Success = $false; Error = 'Empty response from the AI.' }
    }
    try {
        $parsed = $text | ConvertFrom-Json
    } catch {
        Write-MechLog ("AI escalation: response was not valid JSON: " + $_.Exception.Message)
        return [pscustomobject]@{ Success = $false; Error = 'Unreadable response from the AI.'; RawText = $text }
    }
    Write-MechLog ("AI escalation succeeded (confidence: {0})" -f $parsed.confidence)
    return [pscustomobject]@{
        Success      = $true
        Verdict      = $parsed.verdict
        Explanation  = $parsed.explanation
        LikelyCauses = @($parsed.likely_causes)
        NextSteps    = @($parsed.next_steps)
        Confidence   = $parsed.confidence
    }
}
