package expo.modules.appsharemirror

/**
 * One Files session per owner token for the current module instance. The
 * session outlives a lost link and a picker round trip; a replaced module
 * closes its sessions and their owned copies.
 */
internal object HomeFileRegistry {
  private val lock = Any()
  private var module: Any? = null
  private val sessions = LinkedHashMap<Int, HomeFileSession>()

  fun bindModule(owner: Any, resumed: Boolean): List<HomeFileSession> {
    val stale = synchronized(lock) {
      if (module === owner) return emptyList()
      val previous = sessions.values.toList()
      sessions.clear()
      module = owner
      previous
    }
    stale.forEach { it.close() }
    return stale
  }

  fun isModule(owner: Any): Boolean = synchronized(lock) { module === owner }

  fun session(owner: Int): HomeFileSession? = synchronized(lock) { sessions[owner] }

  fun open(
    moduleOwner: Any, owner: Int, macId: String, revision: String,
    source: MirrorHomeRouteSource, hello: MirrorNegotiatedHello,
    picks: HomeFilePicks, keepAwake: (Boolean) -> Unit = {},
    publish: (HomeFilesEvent) -> Unit,
  ): HomeFileSession? {
    val replaced: HomeFileSession?
    val session: HomeFileSession
    synchronized(lock) {
      if (module !== moduleOwner) return null
      val existing = sessions[owner]
      if (existing != null && existing.macId == macId && existing.revision == revision) return existing
      replaced = existing
      if (existing != null) sessions.remove(owner)
      session = HomeFileSession(owner, macId, revision, source, hello, picks, publish, keepAwake)
      sessions[owner] = session
    }
    // The same owner number for another Mac is a new session, never the old one.
    replaced?.close()
    return session
  }

  fun remove(owner: Int): HomeFileSession? = synchronized(lock) { sessions.remove(owner) }

  fun onForeground() {
    val current = synchronized(lock) { sessions.values.toList() }
    current.forEach { it.foreground() }
  }

  fun onBackground() {
    val current = synchronized(lock) { sessions.values.toList() }
    current.forEach { it.background() }
  }

  fun destroy(moduleOwner: Any): List<HomeFileSession> {
    val stale = synchronized(lock) {
      if (module !== moduleOwner) return emptyList()
      val previous = sessions.values.toList()
      sessions.clear()
      module = null
      previous
    }
    stale.forEach { it.close() }
    return stale
  }
}
