#if os(iOS) || GOCO_STREAMING_TESTS
//
//  Created by Dimitrios Chatzieleftheriou on 26/05/2020.
//  Copyright © 2020 Decimal. All rights reserved.
//

import Foundation

/// A convenient type that holds tasks in a two-way manner, such as `URLSessionTask` to `NetworkDataStream` and reversed
struct BiMap<Left, Right> where Left: Hashable, Right: Hashable {
    private var leftToRight: [Left: Right] = [:]
    private var rightToLeft: [Right: Left] = [:]

    var isEmpty: Bool {
        leftToRight.isEmpty && rightToLeft.isEmpty
    }

    var leftValues: [Left] {
        leftToRight.lazy.map(\.key)
    }

    var rightValues: [Right] {
        leftToRight.lazy.map(\.value)
    }

    subscript(_ left: Left) -> Right? {
        get { leftToRight[left] }
        set {
            if let oldRight = leftToRight.removeValue(forKey: left) {
                rightToLeft.removeValue(forKey: oldRight)
            }
            guard let newValue = newValue else {
                return
            }
            if let oldLeft = rightToLeft.removeValue(forKey: newValue) {
                leftToRight.removeValue(forKey: oldLeft)
            }
            leftToRight[left] = newValue
            rightToLeft[newValue] = left
        }
    }

    subscript(_ right: Right) -> Left? {
        get { rightToLeft[right] }
        set {
            if let oldLeft = rightToLeft.removeValue(forKey: right) {
                leftToRight.removeValue(forKey: oldLeft)
            }
            guard let newValue = newValue else {
                return
            }
            if let oldRight = leftToRight.removeValue(forKey: newValue) {
                rightToLeft.removeValue(forKey: oldRight)
            }
            rightToLeft[right] = newValue
            leftToRight[newValue] = right
        }
    }
}
#endif
