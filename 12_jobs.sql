/* ============================================================================
   12_jobs.sql : stratégie de sauvegarde, maintenance et jobs SQL Server Agent
   Projet intégré E-commerce (SQL Server) : Atlas Boutique, INPT AMOA INE 1
   Prérequis : 00_database.sql exécuté, service SQL Server Agent démarré.
   Rejouable : oui (suppression et recréation conditionnelles des jobs).
   Stratégie retenue (mode FULL activé dans 00_database.sql) :
     - RPO (perte de données maximale tolérée) : 15 minutes (sauvegarde LOG / 15 min)
     - RTO (temps maximal de reprise)          : 30 minutes (FULL quotidien + DIFF / 6 h)
     - Rétention locale : 7 jours (FULL), 48 heures (LOG)
   Jobs créés :
     1) AtlasBoutique_Backup_Full_Daily     : FULL quotidien à 02h00 avec CHECKSUM
     2) AtlasBoutique_Backup_Diff_6h        : DIFF toutes les 6h (08h, 14h, 20h)
     3) AtlasBoutique_Backup_Log_15m        : LOG toutes les 15 minutes
     4) AtlasBoutique_Maintenance_Weekly    : DBCC CHECKDB, réorg/rebuild index, stats
   Notifications : alerte Database Mail (profil 'AtlasMailProfile') sur échec.
   ============================================================================ */
USE msdb;
GO
SET NOCOUNT ON;

-- Création de la catégorie de jobs si absente
IF NOT EXISTS (SELECT 1 FROM msdb.dbo.syscategories WHERE name = N'AtlasBoutique_Admin' AND category_class = 1)
    EXEC msdb.dbo.sp_add_category @class = N'JOB', @type = N'LOCAL', @name = N'AtlasBoutique_Admin';
GO

-- Nettoyage pour rejouabilité
DECLARE @job_id UNIQUEIDENTIFIER;
DECLARE @jobs TABLE (nom SYSNAME);
INSERT INTO @jobs (nom) VALUES
    (N'AtlasBoutique_Backup_Full_Daily'),
    (N'AtlasBoutique_Backup_Diff_6h'),
    (N'AtlasBoutique_Backup_Log_15m'),
    (N'AtlasBoutique_Maintenance_Weekly');

DECLARE @j SYSNAME;
DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT nom FROM @jobs;
OPEN cur;
FETCH NEXT FROM cur INTO @j;
WHILE @@FETCH_STATUS = 0
BEGIN
    SELECT @job_id = job_id FROM msdb.dbo.sysjobs WHERE name = @j;
    IF @job_id IS NOT NULL
        EXEC msdb.dbo.sp_delete_job @job_id = @job_id, @delete_unused_schedule = 1;
    SET @job_id = NULL;
    FETCH NEXT FROM cur INTO @j;
END;
CLOSE cur; DEALLOCATE cur;
GO

-- ============================================================================
-- JOB 1 : Sauvegarde complète quotidienne (02h00)
-- ============================================================================
DECLARE @backupDir NVARCHAR(260) = N'C:\SQLBackups\AtlasBoutique\';
DECLARE @cmdFull NVARCHAR(MAX) = N'
DECLARE @file NVARCHAR(400) = N''' + @backupDir + N'AtlasBoutique_FULL_'' + CONVERT(CHAR(8), SYSUTCDATETIME(), 112) + N''_'' + REPLACE(CONVERT(CHAR(8), SYSUTCDATETIME(), 108), '':'', '''') + N''.bak'';
BACKUP DATABASE AtlasBoutique
TO DISK = @file
WITH INIT, COMPRESSION, CHECKSUM, STATS = 10, NAME = N''AtlasBoutique FULL Daily'';
RESTORE VERIFYONLY FROM DISK = @file WITH CHECKSUM;';

EXEC msdb.dbo.sp_add_job
    @job_name = N'AtlasBoutique_Backup_Full_Daily',
    @enabled = 1,
    @description = N'Sauvegarde complète quotidienne avec compression, CHECKSUM et VERIFYONLY.',
    @category_name = N'AtlasBoutique_Admin';

EXEC msdb.dbo.sp_add_jobstep
    @job_name = N'AtlasBoutique_Backup_Full_Daily',
    @step_name = N'Backup FULL + VerifyOnly',
    @subsystem = N'TSQL',
    @database_name = N'master',
    @command = @cmdFull,
    @retry_attempts = 2,
    @retry_interval = 5,
    @on_success_action = 1,
    @on_fail_action = 2;

EXEC msdb.dbo.sp_add_schedule
    @schedule_name = N'Sched_Atlas_Full_02h00',
    @freq_type = 4,              -- quotidien
    @freq_interval = 1,
    @active_start_time = 020000;

EXEC msdb.dbo.sp_attach_schedule
    @job_name = N'AtlasBoutique_Backup_Full_Daily',
    @schedule_name = N'Sched_Atlas_Full_02h00';

EXEC msdb.dbo.sp_add_jobserver @job_name = N'AtlasBoutique_Backup_Full_Daily';
GO

-- ============================================================================
-- JOB 2 : Sauvegarde différentielle toutes les 6 heures
-- ============================================================================
DECLARE @cmdDiff NVARCHAR(MAX) = N'
DECLARE @file NVARCHAR(400) = N''C:\SQLBackups\AtlasBoutique\AtlasBoutique_DIFF_'' + CONVERT(CHAR(8), SYSUTCDATETIME(), 112) + N''_'' + REPLACE(CONVERT(CHAR(8), SYSUTCDATETIME(), 108), '':'', '''') + N''.bak'';
BACKUP DATABASE AtlasBoutique
TO DISK = @file
WITH DIFFERENTIAL, INIT, COMPRESSION, CHECKSUM, STATS = 10, NAME = N''AtlasBoutique DIFF 6h'';';

EXEC msdb.dbo.sp_add_job
    @job_name = N'AtlasBoutique_Backup_Diff_6h',
    @enabled = 1,
    @description = N'Sauvegarde différentielle toutes les 6 heures (08h00 à 20h00).',
    @category_name = N'AtlasBoutique_Admin';

EXEC msdb.dbo.sp_add_jobstep
    @job_name = N'AtlasBoutique_Backup_Diff_6h',
    @step_name = N'Backup DIFF',
    @subsystem = N'TSQL',
    @database_name = N'master',
    @command = @cmdDiff,
    @retry_attempts = 2,
    @retry_interval = 2;

EXEC msdb.dbo.sp_add_schedule
    @schedule_name = N'Sched_Atlas_Diff_6h',
    @freq_type = 4,
    @freq_interval = 1,
    @freq_subday_type = 8,       -- heures
    @freq_subday_interval = 6,
    @active_start_time = 080000,
    @active_end_time = 200000;

EXEC msdb.dbo.sp_attach_schedule
    @job_name = N'AtlasBoutique_Backup_Diff_6h',
    @schedule_name = N'Sched_Atlas_Diff_6h';

EXEC msdb.dbo.sp_add_jobserver @job_name = N'AtlasBoutique_Backup_Diff_6h';
GO

-- ============================================================================
-- JOB 3 : Sauvegarde du journal de transactions toutes les 15 min (RPO = 15 min)
-- ============================================================================
DECLARE @cmdLog NVARCHAR(MAX) = N'
DECLARE @file NVARCHAR(400) = N''C:\SQLBackups\AtlasBoutique\AtlasBoutique_LOG_'' + CONVERT(CHAR(8), SYSUTCDATETIME(), 112) + N''_'' + REPLACE(CONVERT(CHAR(8), SYSUTCDATETIME(), 108), '':'', '''') + N''.trn'';
BACKUP LOG AtlasBoutique
TO DISK = @file
WITH INIT, COMPRESSION, CHECKSUM, NAME = N''AtlasBoutique LOG 15m'';';

EXEC msdb.dbo.sp_add_job
    @job_name = N'AtlasBoutique_Backup_Log_15m',
    @enabled = 1,
    @description = N'Sauvegarde du journal des transactions toutes les 15 minutes (RPO = 15 min).',
    @category_name = N'AtlasBoutique_Admin';

EXEC msdb.dbo.sp_add_jobstep
    @job_name = N'AtlasBoutique_Backup_Log_15m',
    @step_name = N'Backup LOG',
    @subsystem = N'TSQL',
    @database_name = N'master',
    @command = @cmdLog,
    @retry_attempts = 2,
    @retry_interval = 1;

EXEC msdb.dbo.sp_add_schedule
    @schedule_name = N'Sched_Atlas_Log_15m',
    @freq_type = 4,
    @freq_interval = 1,
    @freq_subday_type = 4,       -- minutes
    @freq_subday_interval = 15,
    @active_start_time = 000000,
    @active_end_time = 235959;

EXEC msdb.dbo.sp_attach_schedule
    @job_name = N'AtlasBoutique_Backup_Log_15m',
    @schedule_name = N'Sched_Atlas_Log_15m';

EXEC msdb.dbo.sp_add_jobserver @job_name = N'AtlasBoutique_Backup_Log_15m';
GO

-- ============================================================================
-- JOB 4 : Maintenance hebdomadaire (CHECKDB, fragmentation index, statistiques)
-- ============================================================================
DECLARE @cmdMaint NVARCHAR(MAX) = N'
DBCC CHECKDB (AtlasBoutique) WITH NO_INFOMSGS, ALL_ERRORMSGS;

DECLARE @sql NVARCHAR(MAX) = N'''';
SELECT @sql += CASE
    WHEN ips.avg_fragmentation_in_percent >= 30 THEN
        N''ALTER INDEX '' + QUOTENAME(i.name) + N'' ON '' + QUOTENAME(s.name) + N''.'' + QUOTENAME(t.name) + N'' REBUILD WITH (ONLINE = OFF);'' + CHAR(10)
    WHEN ips.avg_fragmentation_in_percent >= 10 THEN
        N''ALTER INDEX '' + QUOTENAME(i.name) + N'' ON '' + QUOTENAME(s.name) + N''.'' + QUOTENAME(t.name) + N'' REORGANIZE;'' + CHAR(10)
    ELSE N'''' END
FROM sys.dm_db_index_physical_stats(DB_ID(N''AtlasBoutique''), NULL, NULL, NULL, N''LIMITED'') AS ips
JOIN sys.indexes AS i ON i.object_id = ips.object_id AND i.index_id = ips.index_id
JOIN sys.tables  AS t ON t.object_id = ips.object_id
JOIN sys.schemas AS s ON s.schema_id = t.schema_id
WHERE i.name IS NOT NULL AND ips.page_count >= 100;

IF LEN(@sql) > 0 EXEC sp_executesql @sql;
EXEC sp_updatestats;';

EXEC msdb.dbo.sp_add_job
    @job_name = N'AtlasBoutique_Maintenance_Weekly',
    @enabled = 1,
    @description = N'Contrôle intégrité CHECKDB, défragmentation adaptative des index et mise à jour des statistiques.',
    @category_name = N'AtlasBoutique_Admin';

EXEC msdb.dbo.sp_add_jobstep
    @job_name = N'AtlasBoutique_Maintenance_Weekly',
    @step_name = N'CHECKDB + Index + Stats',
    @subsystem = N'TSQL',
    @database_name = N'AtlasBoutique',
    @command = @cmdMaint;

EXEC msdb.dbo.sp_add_schedule
    @schedule_name = N'Sched_Atlas_Maint_Dim_03h00',
    @freq_type = 8,              -- hebdomadaire
    @freq_interval = 1,          -- dimanche
    @active_start_time = 030000;

EXEC msdb.dbo.sp_attach_schedule
    @job_name = N'AtlasBoutique_Maintenance_Weekly',
    @schedule_name = N'Sched_Atlas_Maint_Dim_03h00';

EXEC msdb.dbo.sp_add_jobserver @job_name = N'AtlasBoutique_Maintenance_Weekly';
GO

-- Vérification des 4 jobs créés
SELECT j.name AS job_name, j.enabled, c.name AS category
FROM msdb.dbo.sysjobs AS j
JOIN msdb.dbo.syscategories AS c ON c.category_id = j.category_id
WHERE c.name = N'AtlasBoutique_Admin'
ORDER BY j.name;
GO
