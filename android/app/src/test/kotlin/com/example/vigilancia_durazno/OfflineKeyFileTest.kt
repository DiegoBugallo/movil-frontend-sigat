package com.example.vigilancia_durazno

import java.io.File
import java.io.IOException
import java.util.concurrent.Callable
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import javax.crypto.AEADBadTagException
import javax.crypto.KeyGenerator
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class OfflineKeyFileTest {
    @get:Rule val temp = TemporaryFolder()

    @Test fun `first open wraps the key and subsequent opens retrieve it without rewriting`() {
        val directory = temp.newFolder()
        val protector = OfflineKeyProtector { wrapper }
        val synced = mutableListOf<File>()
        val first = OfflineKeyFile(directory, protector, synced::add).get(create = true)
        val file = File(directory, "sigat-offline-key.v1")
        val original = file.readBytes()
        assertEquals(listOf(directory, directory.parentFile), synced)
        assertEquals(OfflineKeyProtector.ENVELOPE_SIZE, original.size)
        assertTrue(first.matches(Regex("^[0-9a-f]{64}$")))
        assertEquals(first, OfflineKeyFile(directory, protector) {}.get(create = false))
        assertArrayEquals(original, file.readBytes())
    }

    @Test fun `failed directory sync never acknowledges the key and retry reuses envelope`() {
        val directory = temp.newFolder()
        val protector = OfflineKeyProtector { wrapper }
        val failing = OfflineKeyFile(directory, protector) { throw IOException("fsync") }
        assertThrows(IOException::class.java) { failing.get(create = true) }
        val file = File(directory, "sigat-offline-key.v1")
        val afterRename = file.readBytes()
        assertThrows(IOException::class.java) { failing.get(create = false) }
        val reopened = OfflineKeyFile(directory, protector) {}
        assertEquals(reopened.get(create = false), reopened.get(create = true))
        assertArrayEquals(afterRename, file.readBytes())
    }

    @Test fun `concurrent first openings agree on one database key`() {
        val directory = temp.newFolder()
        val protector = OfflineKeyProtector { wrapper }
        val pool = Executors.newFixedThreadPool(2)
        val start = CountDownLatch(1)
        try {
            val open = Callable {
                start.await()
                OfflineKeyFile(directory, protector) {}.get(create = true)
            }
            val first = pool.submit(open)
            val second = pool.submit(open)
            start.countDown()
            assertEquals(first.get(), second.get())
        } finally {
            pool.shutdownNow()
        }
    }

    @Test fun `existing database without envelope never generates a key`() {
        val directory = temp.newFolder()
        val protector = OfflineKeyProtector { error("No se debe consultar el Keystore") }
        val store = OfflineKeyFile(directory, protector) {}
        assertThrows(IllegalStateException::class.java) { store.get(create = false) }
        assertFalse(File(directory, "sigat-offline-key.v1").exists())
    }

    @Test fun `tampered envelope is not silently replaced even when create is true`() {
        val directory = temp.newFolder()
        val protector = OfflineKeyProtector { wrapper }
        val store = OfflineKeyFile(directory, protector) {}
        store.get(create = true)
        val file = File(directory, "sigat-offline-key.v1")
        val tampered = file.readBytes().apply { this[lastIndex] = (last().toInt() xor 1).toByte() }
        file.writeBytes(tampered)
        assertThrows(AEADBadTagException::class.java) { store.get(create = true) }
        assertArrayEquals(tampered, file.readBytes())
    }

    private val wrapper = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
}
