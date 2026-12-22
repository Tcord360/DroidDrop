import Foundation
import NetFS
let a = CommandLine.arguments
let open: NSMutableDictionary = a[2].contains("n") ? [kNAUIOptionKey: kNAUIOptionNoUI] : [:]
if a[2].contains("g") { open[kNetFSUseGuestKey] = true }
let opts: NSMutableDictionary = a[2].contains("s") ? [kNetFSSoftMountKey: true] : [:]
var p: Unmanaged<CFArray>?
let c = NetFSMountURLSync(URL(string: a[1])! as CFURL, nil, nil, nil, open as CFMutableDictionary, opts as CFMutableDictionary, &p)
print("mount", a[2], c, (p?.takeRetainedValue() as? [String]) ?? [])
