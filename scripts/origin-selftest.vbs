' ============================================================================
' origin-selftest.vbs - drive Origin self-test through the COM interface
'
' WHY THIS FILE IS PURE ASCII:
'   VBScript reads .vbs files as ANSI (system code page), NOT UTF-8.
'   Chinese characters in string literals can break the parser.
'   So: no non-ASCII bytes anywhere in this file.
'
' HOW IT WORKS:
'   Origin registers itself as an out-of-process COM server:
'       HKCR\Origin.Application   -> CLSID {B0F21977-8AAB-4632-A73D-528B909C5663}
'       HKCR\Origin.ApplicationSI -> CLSID {2F234A01-A4EB-4EAB-A130-A13C97953F0B}
'       LocalServer32 = C:\PROG~FBU\ORIG~UQ4\ORIG~IIR\Origin64.exe
'
'   Origin.Application   starts a NEW automation instance.
'   Origin.ApplicationSI attaches to the ALREADY RUNNING instance.
'   OriginLab's own RunOriginFile.exe uses BOTH (we saw both strings in it);
'   the SI one is what reaches the instance the user actually sees.
'   So we try SI first, then plain.
'
' PATHS:
'   Files inside the prefix  -> C:\...   (C: is the prefix drive_c)
'   Files on the host        -> Z:\...   (Z: maps to the unix root /)
' ============================================================================
Option Explicit

Dim oApp, fso, sPy, sReport, sCmd, nTry, nRound, aCmds, bDone, t0
Dim aProgId, nPid

sPy     = "C:\Program Files\OriginLab\Origin2025b\origin_selftest.cpp"
sReport = "Z:\home\ZY\.local\state\neutron-origin\selftest-report.txt"

Set fso = CreateObject("Scripting.FileSystemObject")

aProgId = Array("Origin.ApplicationSI", "Origin.Application")
Set oApp = Nothing
For nPid = 0 To UBound(aProgId)
    WScript.Echo "[vbs] trying CreateObject(""" & aProgId(nPid) & """) ..."
    On Error Resume Next
    Err.Clear
    Set oApp = CreateObject(aProgId(nPid))
    If Err.Number <> 0 Then
        WScript.Echo "[vbs]   failed: " & Err.Description & " (err " & Err.Number & ")"
        Err.Clear
    Else
        WScript.Echo "[vbs]   connected via " & aProgId(nPid)
        Exit For
    End If
    On Error Goto 0
Next

If oApp Is Nothing Then
    WScript.Echo "[vbs] could not connect to Origin at all"
    WScript.Quit 2
End If

On Error Resume Next
oApp.Visible = True
Err.Clear
On Error Goto 0

WScript.Echo "[vbs] waiting 10s for Origin to settle ..."
WScript.Sleep 10000

Dim sProbe, sProbeFile
sProbe     = "Z:\home\ZY\.local\state\neutron-origin\com-probe.txt"
sProbeFile = "type ""COM_PROBE_OK"" > """ & sProbe & """;"
WScript.Echo "[vbs] probe: " & sProbeFile
On Error Resume Next
Err.Clear
oApp.Execute sProbeFile
If Err.Number <> 0 Then
    WScript.Echo "[vbs] probe error " & Err.Number & ": " & Err.Description
    Err.Clear
End If
On Error Goto 0
t0 = 0
Do While t0 < 40
    WScript.Sleep 100
    t0 = t0 + 1
    If fso.FileExists(sProbe) Then Exit Do
Loop
If fso.FileExists(sProbe) Then
    WScript.Echo "[vbs] PROBE OK - Execute reaches LabTalk and Origin can write files"
Else
    WScript.Echo "[vbs] PROBE FAILED - Execute did not reach a working LabTalk"
End If

aCmds = Array("run -p """ & sPy & """;", "python """ & sPy & """;", "ed.open """ & sPy & """;")

bDone = False
For nRound = 1 To 8
    If fso.FileExists(sReport) Then
        bDone = True
        Exit For
    End If
    For nTry = 0 To UBound(aCmds)
        sCmd = aCmds(nTry)
        On Error Resume Next
        Err.Clear
        oApp.Execute sCmd
        If Err.Number <> 0 Then
            WScript.Echo "[vbs] r" & nRound & " ERR " & Err.Number & ": " & Err.Description
            Err.Clear
        Else
            WScript.Echo "[vbs] r" & nRound & " sent: " & sCmd
        End If
        On Error Goto 0
        t0 = 0
        Do While t0 < 50
            WScript.Sleep 100
            t0 = t0 + 1
            If fso.FileExists(sReport) Then
                bDone = True
                Exit Do
            End If
        Loop
        If bDone Then Exit For
    Next
    If bDone Then Exit For
    WScript.Echo "[vbs] round " & nRound & " done"
Next

If bDone Then
    WScript.Echo "[vbs] report appeared - self-test executed"
    WScript.Quit 0
End If

WScript.Echo "[vbs] no report yet"
WScript.Echo "[vbs] manual: exec(open(r'C:\Program Files\OriginLab\Origin2025b\origin_selftest.cpp', encoding='utf-8').read())"
WScript.Quit 3
