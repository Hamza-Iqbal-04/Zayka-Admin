Set oShell = CreateObject("WScript.Shell")
oShell.CurrentDirectory = "C:\Users\DELL\Desktop\Admin\web\downloads"
oShell.Run "QorePrint.exe", 0, False
Set oShell = Nothing
