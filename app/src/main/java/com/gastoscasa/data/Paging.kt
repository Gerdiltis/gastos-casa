package com.gastoscasa.data

import java.util.UUID

/** Pide páginas de [pageSize] filas (posiciones desde-hasta, ambas incluidas) hasta que una venga incompleta. */
internal suspend fun <T> loadPages(pageSize: Int = 1000, page: suspend (from: Long, to: Long) -> List<T>): List<T> {
    val all = mutableListOf<T>()
    var from = 0L
    while (true) {
        val rows = page(from, from + pageSize - 1)
        all += rows
        if (rows.size < pageSize) return all
        from += pageSize
    }
}

/** Nombre único: reutilizar un canal que aún se está cerrando dejaría la pantalla sin avisos. */
internal fun channelName(kind: String, groupId: String) = "$kind-$groupId-${UUID.randomUUID()}"
