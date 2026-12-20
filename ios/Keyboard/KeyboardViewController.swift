import SwiftUI
import UIKit

final class KeyboardViewController: UIInputViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: KeyboardView(model: .shared))
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        let height = view.heightAnchor.constraint(equalToConstant: KeyboardView.height)
        height.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height,
        ])
        host.didMove(toParent: self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        KeyboardModel.shared.attach(self)
    }

    // needsInputModeSwitchKey is only reliable once the view is laid out in its host.
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let needs = needsInputModeSwitchKey
        if KeyboardModel.shared.needsInputModeSwitchKey != needs { KeyboardModel.shared.needsInputModeSwitchKey = needs }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        KeyboardModel.shared.detach(self)
    }

    override func textDidChange(_ textInput: UITextInput?) {
        KeyboardModel.shared.refreshUndo()
    }
}
