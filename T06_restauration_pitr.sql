/* ============================================================================
   T06_restauration_pitr.sql : scénario de restauration à un instant précis (PITR)
   Objectif : démontrer la récupération après suppression accidentelle (section 6.7).
   Prérequis : mode FULL (00_database.sql), dossier C:\SQLBackups\AtlasBoutique\.
   ============================================================================ */
USE master;
GO
SET NOCOUNT ON;

-- 1) Sauvegarde complète de référence
BACKUP DATABASE AtlasBoutique
TO DISK = N'C:\SQLBackups\AtlasBoutique\PITR_demo_FULL.bak'
WITH INIT, COMPRESSION, CHECKSUM;
GO

-- 2) Relevé du timestamp AVANT incident (instant cible)
SELECT SYSUTCDATETIME() AS instant_avant_incident;
WAITFOR DELAY '00:00:02';

-- 3) Simulation de l'incident : suppression accidentelle sur une table de test
USE AtlasBoutique;
CREATE TABLE dbo.DemoPITR (id INT IDENTITY(1,1) PRIMARY KEY, libelle NVARCHAR(100));
INSERT INTO dbo.DemoPITR (libelle) VALUES (N'Donnée critique 1'), (N'Donnée critique 2');

DECLARE @t_cible NVARCHAR(30) = CONVERT(NVARCHAR(30), SYSUTCDATETIME(), 126);
PRINT N'Instant cible à conserver (STOPAT) : ' + @t_cible;
WAITFOR DELAY '00:00:03';

-- Erreur humaine
DELETE FROM dbo.DemoPITR;
SELECT COUNT(*) AS lignes_apres_erreur FROM dbo.DemoPITR; -- attendu : 0
GO

-- 4) Sauvegarde de fin de journal (tail-log backup)
USE master;
BACKUP LOG AtlasBoutique
TO DISK = N'C:\SQLBackups\AtlasBoutique\PITR_demo_TAIL.trn'
WITH INIT, COMPRESSION, CHECKSUM, NORECOVERY;
GO

-- 5) Restauration dans une base témoin AtlasBoutique_PITR (pour ne pas écraser l'originale)
/* Remplacer @STOPAT par l'horodatage exact affiché à l'étape 3 :
RESTORE DATABASE AtlasBoutique_PITR
FROM DISK = N'C:\SQLBackups\AtlasBoutique\PITR_demo_FULL.bak'
WITH MOVE N'AtlasBoutique_primary' TO N'C:\SQLData\AtlasBoutique_PITR_primary.mdf',
     MOVE N'AtlasBoutique_ref'     TO N'C:\SQLData\AtlasBoutique_PITR_ref.ndf',
     MOVE N'AtlasBoutique_data'    TO N'C:\SQLData\AtlasBoutique_PITR_data.ndf',
     MOVE N'AtlasBoutique_hist'    TO N'C:\SQLData\AtlasBoutique_PITR_hist.ndf',
     MOVE N'AtlasBoutique_log'     TO N'C:\SQLData\AtlasBoutique_PITR_log.ldf',
     NORECOVERY, REPLACE;

RESTORE LOG AtlasBoutique_PITR
FROM DISK = N'C:\SQLBackups\AtlasBoutique\PITR_demo_TAIL.trn'
WITH STOPAT = N'2026-12-27T10:50:00.000', RECOVERY;
*/

-- 6) Remise en ligne de la base principale (hors scénario NORECOVERY complet)
-- RESTORE DATABASE AtlasBoutique WITH RECOVERY;
-- Vérification attendue sur AtlasBoutique_PITR : SELECT COUNT(*) FROM AtlasBoutique_PITR.dbo.DemoPITR; -> 2 lignes
GO
