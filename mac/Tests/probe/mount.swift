import Foundation
import NetFS
let a = CommandLine.arguments
let opts = NSMutableDictionary()
var at: CFURL?
if a.count > 2 { at = URL(fileURLWithPath: a[2]) as CFURL; opts[kNetFSMountAtMountDirKey] = true }
var p: Unmanaged<CFArray>?
let c = NetFSMountURLSync(URL(string: a[1])! as CFURL, at, nil, nil, [kNAUIOptionKey: kNAUIOptionNoUI, kNetFSUseGuestKey: true] as NSMutableDictionary as CFMutableDictionary, opts as CFMutableDictionary, &p)
print("mount", c, (p?.takeRetainedValue() as? [String]) ?? [])
