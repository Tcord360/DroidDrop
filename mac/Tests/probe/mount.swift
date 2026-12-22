import Foundation
import NetFS
let a = CommandLine.arguments
var p: Unmanaged<CFArray>?
let c = NetFSMountURLSync(URL(string: a[1])! as CFURL, nil, nil, nil, [kNAUIOptionKey: kNAUIOptionNoUI, kNetFSUseGuestKey: true] as NSMutableDictionary as CFMutableDictionary, nil, &p)
print("mount", c, (p?.takeRetainedValue() as? [String]) ?? [])
