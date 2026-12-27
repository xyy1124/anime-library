Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
appDir = fso.GetParentFolderName(WScript.ScriptFullName)
exe = appDir & "\app\" & ChrW(&H756A) & ChrW(&H5267) & ChrW(&H5E93) & ".exe"
sh.Run Chr(34) & exe & Chr(34), 1, False
