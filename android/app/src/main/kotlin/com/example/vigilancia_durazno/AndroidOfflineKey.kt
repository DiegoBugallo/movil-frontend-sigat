package com.example.vigilancia_durazno

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

internal fun androidOfflineKey(context: Context): OfflineKeyFile = OfflineKeyFile(
    context.noBackupFilesDir,
    OfflineKeyProtector(::wrappingKey),
    ::syncDirectory,
)

private const val KEYSTORE = "AndroidKeyStore"
private const val ALIAS = "sigat.offline.wrap.v1"

private fun wrappingKey(create: Boolean): SecretKey {
    val store = KeyStore.getInstance(KEYSTORE).apply { load(null) }
    val existing = store.getKey(ALIAS, null)
    if (existing != null) return existing as SecretKey
    check(create && !store.containsAlias(ALIAS)) { "Falta la clave de Android Keystore." }
    return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE).run {
        init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(256)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true)
                .build(),
        )
        generateKey()
    }
}

private fun syncDirectory(directory: File) {
    val fd = Os.open(directory.path, OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW, 0)
    try {
        check(OsConstants.S_ISDIR(Os.fstat(fd).st_mode))
        Os.fsync(fd)
    } finally {
        Os.close(fd)
    }
}
