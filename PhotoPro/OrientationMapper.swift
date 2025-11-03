//
//  OrientationMapper.swift
//  PhotoPro
//

import UIKit
import CoreGraphics

enum OrientationMapper {
    static func angleDegrees(for io: UIInterfaceOrientation) -> CGFloat {
        switch io {
        case .portrait:           return 0
        case .landscapeRight:     return 90
        case .portraitUpsideDown: return 180
        case .landscapeLeft:      return 270
        default:                  return 0
        }
    }
}
