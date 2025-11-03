//
//  CameraModel.swift
//  PhotoPro
//

import Foundation
import AVFoundation
import Photos
import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit
import ImageIO

@MainActor
final class CameraModel: NSObject, ObservableObject,
                         AVCapturePhotoCaptureDelegate,
                         AVCaptureVideoDataOutputSampleBufferDelegate {

    // MARK: - Published state
    @Published var isSessionRunning = false

    // EV control
    @Published var minEV: Float = -2
    @Published var maxEV: Float =  2
    @Published var ev:    Float =  0 { didSet { setExposureBias(ev) } }

    // Presets
    enum Preset: String, CaseIterable {
        case photoPro = "PhotoPro", milkTea = "Milk Tea", seaSalt = "Sea Salt",
             almond = "Almond", matcha = "Matcha", noisette = "Noisette"
    }
    @Published var preset: Preset = .photoPro
    @Published var presetIntensity: Double = 1.0   // 0…1

    // Live filtered overlay image
    @Published var previewCGImage: CGImage?

    // Single source of truth for orientation
    @Published var previewOrientation: AVCaptureVideoOrientation = .portrait

    // MARK: - Capture plumbing
    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let ciContext = CIContext()

    private var device: AVCaptureDevice?
    private var pinchStartZoom: CGFloat = 1.0
    private var orientationObserver: NSObjectProtocol?

    // MARK: - Configure
    func configure() {
        sessionQueue.async {
            self.session.beginConfiguration()
            self.session.sessionPreset = .photo

            // Input
            guard
                let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                let input  = try? AVCaptureDeviceInput(device: device)
            else { print("No camera available"); return }

            self.device = device
            if self.session.canAddInput(input) { self.session.addInput(input) }

            // Still output
            if self.session.canAddOutput(self.photoOutput) {
                self.session.addOutput(self.photoOutput)
                self.photoOutput.isHighResolutionCaptureEnabled = true
            }

            // Video output for live frames
            self.videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            self.videoOutput.alwaysDiscardsLateVideoFrames = true
            if self.session.canAddOutput(self.videoOutput) {
                self.session.addOutput(self.videoOutput)
                self.videoOutput.setSampleBufferDelegate(self, queue: self.sessionQueue)
            }

            self.session.commitConfiguration()

            // EV bounds
            DispatchQueue.main.async {
                self.minEV = device.minExposureTargetBias
                self.maxEV = device.maxExposureTargetBias
                self.ev    = 0
            }

            // Orientation updates
            DispatchQueue.main.async {
                self.updateOrientationFromUI()
                UIDevice.current.beginGeneratingDeviceOrientationNotifications()
                self.orientationObserver = NotificationCenter.default.addObserver(
                    forName: UIDevice.orientationDidChangeNotification,
                    object: nil, queue: .main
                ) { [weak self] _ in
                    self?.updateOrientationFromUI()
                }
            }
            self.start()
        }
    }

    func start() {
        sessionQueue.async {
            guard !self.session.isRunning else { return }
            self.session.startRunning()
            DispatchQueue.main.async { self.isSessionRunning = true }
        }
    }

    func stop() {
        sessionQueue.async {
            guard self.session.isRunning else { return }
            self.session.stopRunning()
            DispatchQueue.main.async {
                self.isSessionRunning = false
                self.previewCGImage = nil
                if let obs = self.orientationObserver {
                    NotificationCenter.default.removeObserver(obs)
                    self.orientationObserver = nil
                }
                UIDevice.current.endGeneratingDeviceOrientationNotifications()
            }
        }
    }

    // MARK: - Focus / Zoom / EV
    func focusAndExpose(at devicePoint: CGPoint) {
        sessionQueue.async {
            guard let d = self.device else { return }
            do {
                try d.lockForConfiguration()
                if d.isFocusPointOfInterestSupported {
                    d.focusPointOfInterest = devicePoint
                    d.focusMode = .continuousAutoFocus
                }
                if d.isExposurePointOfInterestSupported {
                    d.exposurePointOfInterest = devicePoint
                    d.exposureMode = .continuousAutoExposure
                }
                d.isSubjectAreaChangeMonitoringEnabled = true
                d.unlockForConfiguration()
            } catch { print("focus error:", error) }
        }
    }

    func handlePinch(scale: CGFloat, state: UIGestureRecognizer.State) {
        sessionQueue.async {
            guard let d = self.device else { return }
            let maxZ = min(d.activeFormat.videoMaxZoomFactor, 10)
            do {
                try d.lockForConfiguration()
                switch state {
                case .began: self.pinchStartZoom = d.videoZoomFactor
                case .changed, .ended:
                    var z = self.pinchStartZoom * scale
                    z = max(1.0, min(z, maxZ))
                    d.videoZoomFactor = z
                default: break
                }
                d.unlockForConfiguration()
            } catch { print("zoom error:", error) }
        }
    }

    private func setExposureBias(_ bias: Float) {
        sessionQueue.async {
            guard let d = self.device else { return }
            let b = max(d.minExposureTargetBias, min(bias, d.maxExposureTargetBias))
            do {
                try d.lockForConfiguration()
                d.setExposureTargetBias(b, completionHandler: nil)
                d.unlockForConfiguration()
            } catch { print("EV error:", error) }
        }
    }

    // MARK: - Capture still → filter → save
    func capture() {
        var settings = AVCapturePhotoSettings()
        if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        }
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        if let error = error { print("capture error:", error); return }
        guard let data = photo.fileDataRepresentation(),
              let inputCI = CIImage(data: data) else { print("no image data"); return }

        let looked = applyLook(preset, intensity: presetIntensity, to: inputCI)

        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else {
            print("sRGB colorspace unavailable"); return
        }
        let finalData: Data
        let usedHEIC: Bool
        if let heic = ciContext.heifRepresentation(of: looked, format: .RGBA8, colorSpace: cs, options: [:]) {
            finalData = heic; usedHEIC = true
        } else if let jpeg = ciContext.jpegRepresentation(of: looked,
                                                          colorSpace: cs,
                                                          options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.95]) {
            finalData = jpeg; usedHEIC = false
        } else { print("export failed"); return }

        if #available(iOS 14, *) {
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                guard status == .authorized || status == .limited else { print("no photo add permission"); return }
                self.saveToPhotos(data: finalData, usedHEIC: usedHEIC)
            }
        } else {
            PHPhotoLibrary.requestAuthorization { status in
                guard status == .authorized else { print("no photo permission"); return }
                self.saveToPhotos(data: finalData, usedHEIC: usedHEIC)
            }
        }
    }

    private func saveToPhotos(data: Data, usedHEIC: Bool) {
        PHPhotoLibrary.shared().performChanges({
            let req = PHAssetCreationRequest.forAsset()
            let opts = PHAssetResourceCreationOptions()
            opts.uniformTypeIdentifier = usedHEIC ? "public.heic" : "public.jpeg"
            req.addResource(with: .photo, data: data, options: opts)
        }, completionHandler: { _, err in
            if let err = err { print("save error:", err) }
            self.writeSidecarJSON()
        })
    }

    // MARK: - Live filtered preview (video frames)
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        var ci = CIImage(cvPixelBuffer: pb)
        // Apply look
        ci = applyLook(preset, intensity: presetIntensity, to: ci)
        // Rotate to the same orientation used by the preview layer
        ci = orient(ci, for: previewOrientation)

        if let cg = ciContext.createCGImage(ci, from: ci.extent) {
            DispatchQueue.main.async { self.previewCGImage = cg }
        }
    }

    // MARK: - Orientation
    private func updateOrientationFromUI() {
        let io: UIInterfaceOrientation = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.interfaceOrientation ?? .portrait
        let vo: AVCaptureVideoOrientation
        switch io {
        case .portrait:           vo = .portrait
        case .landscapeLeft:      vo = .landscapeLeft
        case .landscapeRight:     vo = .landscapeRight
        case .portraitUpsideDown: vo = .portraitUpsideDown
        default:                  vo = .portrait
        }
        previewOrientation = vo
    }

    private func orient(_ img: CIImage, for vo: AVCaptureVideoOrientation) -> CIImage {
        switch vo {
        case .portrait:           return img
        case .landscapeRight:     return img.oriented(.right)   // 90° CW
        case .portraitUpsideDown: return img.oriented(.down)    // 180°
        case .landscapeLeft:      return img.oriented(.left)    // 270°
        @unknown default:         return img
        }
    }

    // MARK: - Look engine (same as before)
    private func applyLook(_ preset: Preset, intensity: Double, to image: CIImage) -> CIImage {
        let t = max(0.0, min(1.0, intensity))
        func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

        var img = image

        let curve = CIFilter.toneCurve()
        curve.inputImage = img
        curve.point0 = CGPoint(x: 0.0,  y: 0.0)
        curve.point1 = CGPoint(x: 0.25, y: 0.10 + 0.10 * t)
        curve.point2 = CGPoint(x: 0.50, y: 0.50)
        curve.point3 = CGPoint(x: 0.75, y: 0.75 + 0.10 * t)
        curve.point4 = CGPoint(x: 1.0,  y: 1.0)
        img = curve.outputImage ?? img

        let cc = CIFilter.colorControls()
        cc.inputImage = img
        cc.saturation = Float(lerp(1.0, 1.06, t))
        cc.contrast   = Float(lerp(1.0, 0.94, t))
        img = cc.outputImage ?? img

        switch preset {
        case .photoPro:
            img = applyTemperature(img, deltaK:  250 * t, tint:  4 * t)
            img = applyBloom(img,       radius:  6,       intensity: 0.18 * t)
        case .milkTea:
            img = applyTemperature(img, deltaK:  500 * t, tint:  6 * t)
            img = applyShadowsHighlights(img, shadows: 0.35 * t, highlights: 0)
            img = applyBloom(img,       radius:  4,       intensity: 0.08 * t)
        case .seaSalt:
            img = applyTemperature(img, deltaK: -500 * t, tint: -4 * t)
            img = applyExposure(img, ev: 0.05 * t)
        case .almond:
            img = applyShadowsHighlights(img, shadows: 0.15 * t, highlights: 0.10 * t)
        case .matcha:
            img = applyTemperature(img, deltaK: -200 * t, tint: -2 * t)
            img = applyHue(img, radians: -0.12 * t)
        case .noisette:
            img = applyExposure(img, ev: -0.08 * t)
            img = applyTemperature(img, deltaK: 200 * t, tint: 3 * t)
            img = applyContrast(img, gain: Float(lerp(1.0, 1.08, t)))
        }
        return img
    }

    // MARK: - Small filter helpers
    private func applyTemperature(_ image: CIImage, deltaK: Double, tint: Double) -> CIImage {
        let f = CIFilter.temperatureAndTint()
        f.inputImage = image
        f.neutral = CIVector(x: 6500, y: 0)
        f.targetNeutral = CIVector(x: 6500 + deltaK, y: tint)
        return f.outputImage ?? image
    }

    private func applyBloom(_ image: CIImage, radius: Double, intensity: Double) -> CIImage {
        guard intensity > 0 else { return image }
        let f = CIFilter.bloom()
        f.inputImage = image
        f.radius = Float(radius)
        f.intensity = Float(intensity)
        return f.outputImage ?? image
    }

    private func applyShadowsHighlights(_ image: CIImage, shadows: Double, highlights: Double) -> CIImage {
        let f = CIFilter.highlightShadowAdjust()
        f.inputImage = image
        f.shadowAmount = Float(shadows)
        f.highlightAmount = Float(highlights)
        return f.outputImage ?? image
    }

    private func applyHue(_ image: CIImage, radians: Double) -> CIImage {
        guard radians != 0 else { return image }
        let f = CIFilter.hueAdjust()
        f.inputImage = image
        f.angle = Float(radians)
        return f.outputImage ?? image
    }

    private func applyExposure(_ image: CIImage, ev: Double) -> CIImage {
        guard ev != 0 else { return image }
        let f = CIFilter.exposureAdjust()
        f.inputImage = image
        f.ev = Float(ev)
        return f.outputImage ?? image
    }

    private func applyContrast(_ image: CIImage, gain: Float) -> CIImage {
        let f = CIFilter.colorControls()
        f.inputImage = image
        f.contrast = gain
        return f.outputImage ?? image
    }

    // MARK: - Sidecar
    private func writeSidecarJSON() {
        struct Sidecar: Codable {
            let version: String, preset: String, intensity: Double, ev: Float, createdAt: String
        }
        let sc = Sidecar(
            version: "1.0", preset: preset.rawValue, intensity: presetIntensity,
            ev: ev, createdAt: ISO8601DateFormatter().string(from: Date())
        )
        do {
            let json = try JSONEncoder().encode(sc)
            guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
                print("documents dir unavailable"); return
            }
            let url = docs.appendingPathComponent("PHOTOPRO_\(Int(Date().timeIntervalSince1970)).crsc.json")
            try json.write(to: url)
            print("Sidecar saved:", url.path)
        } catch { print("Sidecar write error:", error) }
    }
}
