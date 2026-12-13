import Foundation
let picker = AppShareFilePickerCoordinator()
let presenter = UIViewController()
let wrong = UUID(), owner = UUID()
var results: [AppShareFileOutcome] = []
let record: (AppShareFileOutcome) -> Void = { results.append($0) }
let received = AppShareVerifiedFile(url:URL(fileURLWithPath:"generated.txt"),name:"generated.txt",byteCount:3)
precondition(!picker.beginSendSource(owner:owner,from:presenter,completion:record))
precondition(!picker.beginExport(received,owner:owner,from:presenter,completion:record))
precondition(results == [.refused(.notCurrent),.refused(.notCurrent)])
let stale = presenter.latest!
presenter.isBeingPresented = true
precondition(!picker.beginSendSource(owner:owner,from:presenter,completion:record))
precondition(presenter.latest === stale && results.count == 3 && results.last == .refused(.notCurrent))
print("PASS refused send and export report failure exactly once and reject transitions")
presenter.isBeingPresented = false
presenter.accepting = true
precondition(picker.beginSendSource(owner:owner,from:presenter,completion:record))
let first = presenter.latest!
precondition(!first.allowsMultipleSelection)
picker.documentPickerWasCancelled(stale)
picker.cancel(owner:wrong)
precondition(results.count == 3)
NotificationCenter.default.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification, object:nil)
picker.documentPickerWasCancelled(first)
precondition(results.count == 4 && results.last == .cancelled && presenter.presentedViewController == nil)
precondition(picker.beginExport(received,owner:wrong,from:presenter,completion:record))
let second = presenter.latest!
picker.presentationControllerDidDismiss(first.presentationController!)
precondition(results.count == 4)
picker.documentPicker(second, didPickDocumentsAt: [received.url])
picker.documentPickerWasCancelled(second)
picker.presentationControllerDidDismiss(second.presentationController!)
precondition(results.count == 5 && results.last == .saved)
print("PASS stale dismissal, exact owner, protected data loss and one synthetic export result")
