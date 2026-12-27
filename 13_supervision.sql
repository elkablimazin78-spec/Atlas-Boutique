/* ============================================================================
   13_supervision.sql : supervision, Extended Events, Query Store & ligne de base
   Projet intégré E-commerce (SQL Server) : Atlas Boutique, INPT AMOA INE 1
   Prérequis : 00_database.sql exécuté (Query Store déjà activé).
   Rejouable : oui (CREATE OR ALTER / recréation conditionnelle de la session XE).
   ============================================================================ */
USE AtlasBoutique;
GO
SET NOCOUNT ON;

-- 1) Configuration fine du Query Store
ALTER DATABASE AtlasBoutique SET QUERY_STORE = ON
(
    OPERATION_MODE = READ_WRITE,
    CLEANUP_POLICY = (STALE_QUERY_THRESHOLD_DAYS = 30),
    DATA_FLUSH_INTERVAL_SECONDS = 60,
    INTERVAL_LENGTH_MINUTES = 15,
    MAX_STORAGE_SIZE_MB = 256,
    QUERY_CAPTURE_MODE = AUTO
);
GO

-- 2) Session Extended Events : requêtes lentes (> 500 ms), blocages et deadlocks
IF EXISTS (SELECT 1 FROM sys.server_event_sessions WHERE name = N'XE_AtlasBoutique_Perf')
    DROP EVENT SESSION XE_AtlasBoutique_Perf ON SERVER;
GO

CREATE EVENT SESSION XE_AtlasBoutique_Perf ON SERVER
ADD EVENT sqlserver.rpc_completed
(
    ACTION (sqlserver.sql_text, sqlserver.database_name, sqlserver.username)
    WHERE (duration > 500000 AND sqlserver.database_name = N'AtlasBoutique') -- > 500 ms
),
ADD EVENT sqlserver.sql_batch_completed
(
    ACTION (sqlserver.sql_text, sqlserver.database_name, sqlserver.username)
    WHERE (duration > 500000 AND sqlserver.database_name = N'AtlasBoutique')
),
ADD EVENT sqlserver.xml_deadlock_report
(
    ACTION (sqlserver.database_name)
),
ADD EVENT sqlserver.error_reported
(
    ACTION (sqlserver.sql_text, sqlserver.username)
    WHERE (severity >= 16 AND sqlserver.database_name = N'AtlasBoutique')
)
ADD TARGET package0.ring_buffer (SET max_memory = 4096)
WITH (MAX_MEMORY = 4096 KB, EVENT_RETENTION_MODE = ALLOW_SINGLE_EVENT_LOSS, STARTUP_STATE = ON);
GO

ALTER EVENT SESSION XE_AtlasBoutique_Perf ON SERVER STATE = START;
GO

-- 3) Requêtes de supervision (indicateurs et seuils d'alerte)
-- A. Taille des fichiers et espace utilisé par filegroup
SELECT f.name AS fichier,
       fg.name AS filegroup,
       CONVERT(DECIMAL(10,2), f.size * 8.0 / 1024) AS taille_allouee_mo,
       CONVERT(DECIMAL(10,2), FILEPROPERTY(f.name, 'SpaceUsed') * 8.0 / 1024) AS espace_utilise_mo,
       CONVERT(DECIMAL(5,1), 100.0 * FILEPROPERTY(f.name, 'SpaceUsed') / NULLIF(f.size, 0)) AS pct_remplissage
FROM sys.database_files AS f
LEFT JOIN sys.filegroups AS fg ON fg.data_space_id = f.data_space_id
ORDER BY fg.name, f.name;

-- B. Top 10 des requêtes les plus consommatrices en lectures logiques (Query Store)
SELECT TOP (10)
    q.query_id,
    qt.query_sql_text,
    SUM(rs.count_executions) AS executions,
    CONVERT(DECIMAL(12,2), AVG(rs.avg_duration) / 1000.0) AS duree_moy_ms,
    CONVERT(DECIMAL(12,1), AVG(rs.avg_logical_io_reads)) AS lectures_logiques_moy
FROM sys.query_store_runtime_stats AS rs
JOIN sys.query_store_plan AS p ON p.plan_id = rs.plan_id
JOIN sys.query_store_query AS q ON q.query_id = p.query_id
JOIN sys.query_store_query_text AS qt ON qt.query_text_id = q.query_text_id
GROUP BY q.query_id, qt.query_sql_text
ORDER BY AVG(rs.avg_logical_io_reads) DESC;

-- C. Sessions bloquées en temps réel (seuil alerte : attente > 5000 ms)
SELECT r.session_id,
       r.blocking_session_id,
       r.wait_type,
       r.wait_time AS attente_ms,
       r.status,
       DB_NAME(r.database_id) AS base_donnees,
       t.text AS requete_en_cours
FROM sys.dm_exec_requests AS r
CROSS APPLY sys.dm_exec_sql_text(r.sql_handle) AS t
WHERE r.blocking_session_id <> 0;

-- D. Historique des dernières sauvegardes (contrôle RPO)
SELECT database_name,
       type AS type_backup, -- D=FULL, I=DIFF, L=LOG
       backup_start_date,
       backup_finish_date,
       DATEDIFF(SECOND, backup_start_date, backup_finish_date) AS duree_sec,
       CONVERT(DECIMAL(10,2), backup_size / 1048576.0) AS taille_mo
FROM msdb.dbo.backupset
WHERE database_name = N'AtlasBoutique'
ORDER BY backup_finish_date DESC;
GO
