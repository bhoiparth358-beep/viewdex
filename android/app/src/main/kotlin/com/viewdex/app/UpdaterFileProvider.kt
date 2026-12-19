package com.viewdex.app

import androidx.core.content.FileProvider

/**
 * Dedicated FileProvider subclass for in-app APK updates so it never conflicts
 * with providers registered by plugins like open_filex or share_plus.
 */
class UpdaterFileProvider : FileProvider()
