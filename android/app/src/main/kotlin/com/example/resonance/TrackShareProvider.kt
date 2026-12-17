package com.example.resonance

import androidx.core.content.FileProvider

class TrackShareProvider : FileProvider() {
    override fun getType(uri: android.net.Uri): String =
        if (uri.lastPathSegment?.endsWith(".reso", ignoreCase = true) == true) {
            "application/x-resonance-track"
        } else {
            super.getType(uri) ?: "application/octet-stream"
        }
}
