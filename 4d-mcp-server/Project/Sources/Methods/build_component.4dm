//%attributes = {"invisible":true}
/* Compiles the project and builds the component, with a new build number.
Run it from the 4D IDE, or headless from the 4d-mcp-server folder:
  tool4d --project Project/4d-mcp-server.4DProject --opening-mode interpreted \
    --startup-method build_component --dataless
Rewrites MCP_version, compiles, then packages with Settings/buildApp.4DSettings.
Stops if the compile fails. Results are appended to build/build_component.txt.
Issue #3
*/
var $build : Text:=String(Num(MCP_version("build"))+1; "00000")  // increment the build string
var $time : Text:=Timestamp

var $log : 4D.FileHandle
var $file : 4D.File
$file:=Folder(fk database folder).file("build/build_component.txt")

If (Not($file.exists))
	$log:=$file.open("write")  // from the beginning
Else 
	$log:=$file.open("append")
End if 


$log.writeLine("start  "+$time)
$log.writeLine("build number "+$build)

//mark:  --- update the build version method
var $code : Text
$code:="// this method is created by build_component and returns <build>|<timestamp>\n"
$code+="#DECLARE($part : Text) : Text\n"
$code+="var $build:=\""+$build+"\"\n"
$code+="var $time:=\""+$time+"\"\n"
$code+="Case of\n"
$code+=": ($part=\"build\")\n"
$code+="return $build\n"
$code+=": ($part=\"time\")\n"
$code+="return $time\n"
$code+="Else\n"
$code+="return $build+\"|\"+$time\n"
$code+="End case\n"
METHOD SET CODE("MCP_version"; $code)

//mark:  --- compile
var $compile : Object
$compile:=Compile project
$log.writeLine("compile success="+String(Bool($compile.success)))

If (Not(Bool($compile.success)))
	$log.writeLine(JSON Stringify($compile.errors)+"\ndone\n==========")
	return 
End if 

//mark:  --- build it
var $settings : 4D.File:=File(Build application settings file)  //default settings
var $built : Boolean

Try  // an uncaught error would end the method before the result is logged
	BUILD APPLICATION($settings.platformPath)
	$built:=(OK=1)
Catch
	$log.writeLine(JSON Stringify(Last errors))
End try

$log.writeLine("package success="+String($built))

$log.writeLine("done\n==========")