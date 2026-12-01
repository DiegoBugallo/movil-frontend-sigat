package com.example.vigilancia_durazno

import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal class OfflineKeyFile(
    private val directory: File,
    private val protector: OfflineKeyProtector,
    private val syncDirectory: (File) -> Unit,
) {
    fun get(create: Boolean): String = synchronized(processLock) {
        val envelope = File(directory, "sigat-offline-key.v1")
        RandomAccessFile(File(directory, "sigat-offline-key.lock"), "rw").use { lock ->
            lock.channel.lock().use {
                val key = if (envelope.exists()) {
                    check(envelope.length() == OfflineKeyProtector.ENVELOPE_SIZE.toLong())
                    protector.unwrap(envelope.readBytes())
                } else {
                    check(create) { "No se encontró la clave de la base existente." }
                    ByteArray(32).also { newKey ->
                        try {
                            SecureRandom().nextBytes(newKey)
                            persist(envelope, protector.wrap(newKey))
                        } catch (e: Exception) {
                            newKey.fill(0)
                            throw e
                        }
                    }
                }
                try {
                    // También se sincroniza al reintentar un rename que no llegó a confirmarse.
                    syncDirectory(directory)
                    syncDirectory(checkNotNull(directory.parentFile))
                    val hex = "0123456789abcdef"
                    buildString(64) {
                        key.forEach { byte ->
                            append(hex[(byte.toInt() and 0xff) ushr 4])
                            append(hex[byte.toInt() and 0x0f])
                        }
                    }
                } finally {
                    key.fill(0)
                }
            }
        }
    }

    private fun persist(envelope: File, wrapped: ByteArray) {
        val staging = File(directory, "sigat-offline-key.tmp")
        FileOutputStream(staging).use { stream ->
            stream.write(wrapped)
            stream.fd.sync()
        }
        // Mismo directorio y acceso exclusivo. Nunca se escribe la clave en claro.
        check(staging.renameTo(envelope)) { "No se pudo instalar la clave local." }
    }

    private companion object {
        val processLock = Any()
    }
}

internal class OfflineKeyProtector(private val wrappingKey: (create: Boolean) -> SecretKey) {
    fun wrap(key: ByteArray): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, wrappingKey(true))
        val iv = cipher.iv
        check(iv.size == IV_SIZE)
        cipher.updateAAD(byteArrayOf(VERSION))
        return byteArrayOf(VERSION) + iv + cipher.doFinal(key)
    }

    fun unwrap(envelope: ByteArray): ByteArray {
        check(envelope.size == ENVELOPE_SIZE && envelope[0] == VERSION)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(
            Cipher.DECRYPT_MODE,
            wrappingKey(false),
            GCMParameterSpec(128, envelope.copyOfRange(1, 1 + IV_SIZE)),
        )
        cipher.updateAAD(byteArrayOf(VERSION))
        return cipher.doFinal(envelope, 1 + IV_SIZE, envelope.size - 1 - IV_SIZE)
    }

    companion object {
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val VERSION: Byte = 1
        private const val IV_SIZE = 12
        const val ENVELOPE_SIZE = 1 + IV_SIZE + 32 + 16
    }
}
