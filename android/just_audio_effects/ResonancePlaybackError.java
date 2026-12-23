package com.ryanheise.just_audio;

import androidx.media3.common.PlaybackException;
import androidx.media3.datasource.HttpDataSource.InvalidResponseCodeException;
import java.util.regex.Pattern;

final class ResonancePlaybackError {
    private static final Pattern URL = Pattern.compile("(?i)https?://[^\\s<>\"']+");
    private static final Pattern CREDENTIAL = Pattern.compile("(?i)\\b(?:authorization|cookie|set-cookie)\\s*[:=].*");
    private static final Pattern PRIVATE_PATH = Pattern.compile("/(?:data/(?:user|user_de)/\\d+|data/data)/\\S+");

    private ResonancePlaybackError() {}

    static String describe(PlaybackException error) {
        StringBuilder description = new StringBuilder(error.getErrorCodeName());
        Throwable cause = error.getCause();
        for (int depth = 0; cause != null && depth < 5; depth++, cause = cause.getCause()) {
            description.append(" · ").append(cause.getClass().getSimpleName());
            if (cause instanceof InvalidResponseCodeException) {
                // This exception also carries response headers and a body.
                // Only the status code belongs in UI or logcat diagnostics.
                description.append(": HTTP ").append(((InvalidResponseCodeException) cause).responseCode);
            } else if (cause.getMessage() != null) {
                String message = cause.getMessage().replace('\r', ' ').replace('\n', ' ');
                message = URL.matcher(message).replaceAll("<media URL>");
                message = CREDENTIAL.matcher(message).replaceAll("<credentials>");
                message = PRIVATE_PATH.matcher(message).replaceAll("<private path>");
                if (!message.isEmpty()) {
                    description.append(": ").append(message.substring(0, Math.min(240, message.length())));
                }
            }
        }
        return description.toString();
    }
}
