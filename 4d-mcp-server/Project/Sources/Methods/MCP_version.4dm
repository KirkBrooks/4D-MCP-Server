//%attributes = {"shared":true}
// this method is created by build_component and returns <build>|<timestamp>
#DECLARE($part : Text) : Text
var $build:="00016"
var $time:="2026-12-30T22:10:31.386Z"
var $checksum:="e572c8f800268f9df83d9d95ebc016a9c7e3ec4016dfa69aa6df1291df76bf4b"
Case of 
	: ($part="build")
		return $build
	: ($part="time")
		return $time
	: ($part="checksum")
		return $checksum
	Else 
		return $build+"|"+$time
End case 
