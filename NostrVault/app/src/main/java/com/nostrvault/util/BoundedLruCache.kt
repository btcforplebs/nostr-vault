package com.nostrvault.util

/**
 * A map that keeps at most [max] entries and drops the least recently used
 * one when full. Thread-safe. For caches whose old entries were dropped in
 * hash order (a ConcurrentHashMap's keys.take), which could drop the entry
 * just added.
 */
class BoundedLruCache<K : Any, V : Any>(private val max: Int) {
    private val map = object : LinkedHashMap<K, V>(16, 0.75f, /* accessOrder = */ true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<K, V>?): Boolean = size > max
    }

    @Synchronized operator fun get(key: K): V? = map[key]

    @Synchronized operator fun set(key: K, value: V) {
        map[key] = value
    }

    @get:Synchronized val size: Int get() = map.size

    @Synchronized fun clear() = map.clear()
}
