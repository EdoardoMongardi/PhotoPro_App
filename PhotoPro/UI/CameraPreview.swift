//
//  CameraPreview.swift
//  PhotoPro
//

import SwiftUI
import AVFoundation
import UIKit

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let orientation: AVCaptureVideoOrientation
    var onTapToFocus: ((CGPoint) -> Void)? = nil
    var onPinch: ((CGFloat, UIGestureRecognizer.State) -> Void)? = nil

    final class VideoPreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var layerTyped: AVCaptureVideoPreviewLayer {
            (layer as? AVCaptureVideoPreviewLayer) ?? AVCaptureVideoPreviewLayer()
        }

        func apply(orientation: AVCaptureVideoOrientation) {
            if let conn = layerTyped.connection, conn.isVideoOrientationSupported {
                conn.videoOrientation = orientation
            }
            layerTyped.videoGravity = .resizeAspectFill
        }
    }

    final class Coordinator: NSObject {
        var parent: CameraPreview
        init(_ parent: CameraPreview) { self.parent = parent }

        @objc func handleTap(_ gr: UITapGestureRecognizer) {
            guard let v = gr.view as? VideoPreviewView else { return }
            let pt = gr.location(in: v)
            let devicePoint = v.layerTyped.captureDevicePointConverted(fromLayerPoint: pt)
            parent.onTapToFocus?(devicePoint)
        }

        @objc func handlePinch(_ gr: UIPinchGestureRecognizer) {
            parent.onPinch?(gr.scale, gr.state)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> VideoPreviewView {
        let v = VideoPreviewView()
        v.layerTyped.session = session
        v.apply(orientation: orientation)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        v.addGestureRecognizer(tap)
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        v.addGestureRecognizer(pinch)
        return v
    }

    func updateUIView(_ uiView: VideoPreviewView, context: Context) {
        if uiView.layerTyped.session !== session {
            uiView.layerTyped.session = session
        }
        uiView.apply(orientation: orientation)
    }
}
