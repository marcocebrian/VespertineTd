//
// Vespertine: TIDAL (unofficial, beta). Plays the listener's own TIDAL subscription through Vespertine's engine. Not made or
// approved by TIDAL: it uses the private API TIDAL's own apps use, so a change on TIDAL's side can stop it working. Off by
// default, and off is off (docs/STREAMING.md).
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation

public enum Tidal {
    /// The provider's id in the streaming core.
    public static let providerID = "tidal"
    /// The service's name as its makers write it: never translated.
    public static let name = "TIDAL"
}
