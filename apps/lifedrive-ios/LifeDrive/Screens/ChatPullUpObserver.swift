import SwiftUI
import UIKit

/// Observe the chat scroll view's existing pan recognizer. Never install a
/// competing recognizer, replace its delegate, or consume a navigation gesture.
struct ChatPullUpObserver:UIViewRepresentable {
    let enabled:Bool
    let onPull:(UIScrollView)->Void

    static func atBottom(_ scroll:UIScrollView)->Bool {
        let bottom=max(-scroll.adjustedContentInset.top,scroll.contentSize.height-scroll.bounds.height+scroll.adjustedContentInset.bottom)
        return scroll.contentOffset.y>=bottom-24
    }
    func makeUIView(context:Context)->Probe {
        let view=Probe();view.backgroundColor = .clear;view.isUserInteractionEnabled=false
        view.enabled=enabled;view.onPull=onPull;return view
    }
    func updateUIView(_ view:Probe,context:Context) {
        view.enabled=enabled;view.onPull=onPull
        if enabled {view.scheduleConnection()} else {view.disconnect()}
    }
    static func dismantleUIView(_ view:Probe,coordinator:()) {view.disconnect();view.onPull=nil}

    final class Probe:UIView {
        var enabled=false
        var onPull:((UIScrollView)->Void)?
        private weak var scroll:UIScrollView?
        private var startedAtBottom=false
        private var start=CGPoint.zero
        private var connecting=false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window==nil {disconnect()} else {scheduleConnection()}
        }
        override func didMoveToSuperview() {super.didMoveToSuperview();disconnect();scheduleConnection()}
        func scheduleConnection() {
            guard enabled,window != nil,scroll==nil,!connecting else{return}
            connecting=true
            DispatchQueue.main.async{[weak self] in self?.connecting=false;self?.connect()}
        }
        private func connect() {
            guard enabled,window != nil else {disconnect();return}
            var ancestor=superview
            while let view=ancestor {
                if let found=view as? UIScrollView {
                    guard scroll !== found else{return}
                    disconnect();scroll=found
                    found.panGestureRecognizer.addTarget(self,action:#selector(panChanged(_:)))
                    return
                }
                ancestor=view.superview
            }
            disconnect()
        }
        func disconnect() {
            scroll?.panGestureRecognizer.removeTarget(self,action:#selector(panChanged(_:)))
            scroll=nil;startedAtBottom=false
        }
        @objc private func panChanged(_ pan:UIPanGestureRecognizer) {
            guard enabled,let scroll,let window=scroll.window else{return}
            switch pan.state {
            case .began:
                startedAtBottom=ChatPullUpObserver.atBottom(scroll)
                start=pan.location(in:window)
            case .ended:
                let point=pan.location(in:window),dy=point.y-start.y,dx=point.x-start.x
                let shouldLoad=startedAtBottom && dy < -60 && abs(dy)>abs(dx)
                startedAtBottom=false
                if shouldLoad {onPull?(scroll)}
            case .cancelled,.failed:startedAtBottom=false
            default:break
            }
        }
    }
}
