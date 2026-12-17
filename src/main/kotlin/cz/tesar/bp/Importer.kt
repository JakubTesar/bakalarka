package cz.tesar.bp

import java.sql.Connection
import kotlin.io.path.exists
import kotlin.io.path.readLines

class Importer(private val config: Config) {
    private val sources = listOf("spotify", "ytmusic")

    fun run() {
        Db.connect().use { conn ->
            conn.autoCommit = false
            conn.createStatement().use { it.execute("TRUNCATE import_raw") }

            conn.prepareStatement("INSERT INTO import_raw (source, line_no, payload) VALUES (?, ?, ?::jsonb)").use { st ->
                for (source in sources) {
                    val records = Jsonl.read(config.dataDir.resolve("$source.jsonl"))
                    records.forEachIndexed { index, record ->
                        st.setString(1, source)
                        st.setInt(2, index + 1)
                        st.setString(3, record.toString())
                        st.addBatch()
                    }
                    st.executeBatch()
                    println("Loaded $source: ${records.size} records")
                }
            }

            conn.createStatement().use { st ->
                st.executeQuery("SELECT source, imported FROM import_track_source()").use { rs ->
                    while (rs.next()) println("Imported ${rs.getString(1)}: ${rs.getInt(2)} new tracks")
                }
                st.executeQuery("SELECT source, count(*) FROM track_source GROUP BY source ORDER BY source").use { rs ->
                    while (rs.next()) println("Total ${rs.getString(1)}: ${rs.getInt(2)}")
                }
            }
            importGroundTruth(conn)
            conn.commit()
        }
    }

    private fun importGroundTruth(conn: Connection) {
        val file = config.groundTruthFile
        if (!file.exists()) return

        val rows = file.readLines().drop(1).filter { it.isNotBlank() }.map { it.split(",", limit = 4) }
        conn.prepareStatement("SELECT add_ground_truth(?, ?, ?, ?)").use { st ->
            for (row in rows) {
                st.setString(1, row[0])
                st.setString(2, row[1])
                st.setBoolean(3, row[2].toBoolean())
                st.setString(4, row.getOrNull(3)?.takeIf { it.isNotBlank() })
                st.execute()
            }
        }
        conn.createStatement().use { st ->
            st.executeQuery("SELECT count(*), count(*) FILTER (WHERE is_match) FROM ground_truth").use { rs ->
                rs.next()
                println("Ground truth: ${rs.getInt(1)} pairs (${rs.getInt(2)} matches)")
            }
        }
    }
}
