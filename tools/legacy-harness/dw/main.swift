import Foundation
let apps = DAWLauncher.installed()
for a in apps { print(a.name, "->", a.url.path) }
print("count:", apps.count)
