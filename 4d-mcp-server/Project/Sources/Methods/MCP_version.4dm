//%attributes = {"shared":true}
// this method is created by build_component and returns <build>|<timestamp>
#DECLARE($part : Text) : Text
var $build:="00015"
var $time:="2026-12-30T21:48:42.984Z"
Case of 
	: ($part="build")
		return $build
	: ($part="time")
		return $time
	Else 
		return $build+"|"+$time
End case 
