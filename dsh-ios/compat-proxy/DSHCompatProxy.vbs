Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
cmd = fso.BuildPath(scriptDir, "start-proxy.cmd")
sh.Run """" & cmd & """", 0, False
