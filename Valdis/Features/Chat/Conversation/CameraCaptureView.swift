import SwiftUI

#if os(iOS)
    import UIKit

    struct CameraCaptureView: UIViewControllerRepresentable {
        var onCancel: () -> Void
        var onCapture: (UIImage) -> Void

        static var isCameraAvailable: Bool {
            UIImagePickerController.isSourceTypeAvailable(.camera)
        }

        func makeUIViewController(context: Context) -> UIImagePickerController {
            let picker = UIImagePickerController()
            picker.sourceType = .camera
            picker.cameraCaptureMode = .photo
            picker.delegate = context.coordinator
            picker.modalPresentationStyle = .fullScreen
            return picker
        }

        func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

        func makeCoordinator() -> Coordinator {
            Coordinator(onCancel: onCancel, onCapture: onCapture)
        }

        final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
            private let onCancel: () -> Void
            private let onCapture: (UIImage) -> Void

            init(onCancel: @escaping () -> Void, onCapture: @escaping (UIImage) -> Void) {
                self.onCancel = onCancel
                self.onCapture = onCapture
            }

            func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
                onCancel()
            }

            func imagePickerController(
                _ picker: UIImagePickerController,
                didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
            ) {
                if let image = info[.originalImage] as? UIImage {
                    onCapture(image)
                } else {
                    onCancel()
                }
            }
        }
    }
#endif
