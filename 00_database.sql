/* ============================================================================
   00_database.sql : création de la base AtlasBoutique
   Projet intégré E-commerce (SQL Server) : Atlas Boutique, INPT AMOA INE 1
   Exécution : connecté à l'instance (n'importe quelle base), compte sysadmin.
   Rejouable : ATTENTION, si la base existe déjà elle est SUPPRIMÉE puis recréée.
   Prérequis : SQL Server 2016 ou plus récent.
   Choix retenus (cahier des charges, MPD) :
     - 3 filegroups explicites : FG_REF (référentiels), FG_DATA (transactions),
       FG_HIST (historiques et audit en ajout seul)
     - collation insensible à la casse (RG-01 : email unique sans tenir compte de la casse)
     - mode de récupération FULL (H-05 : restauration à un instant précis)
     - Query Store activé dès la création (H-06 : supervision)
   ============================================================================ */
USE master;
GO
SET NOCOUNT ON;

-- Dossiers par défaut de l'instance (fonctionne sous Windows, Linux et Docker)
DECLARE @data NVARCHAR(260) = CONVERT(NVARCHAR(260), SERVERPROPERTY('InstanceDefaultDataPath'));
DECLARE @log  NVARCHAR(260) = CONVERT(NVARCHAR(260), SERVERPROPERTY('InstanceDefaultLogPath'));

IF @data IS NULL OR @log IS NULL
BEGIN
    RAISERROR(N'Dossiers par défaut introuvables : renseigner @data et @log à la main.', 16, 1);
    RETURN;
END;

-- Rejouabilité : suppression de la base si elle existe
IF DB_ID(N'AtlasBoutique') IS NOT NULL
BEGIN
    ALTER DATABASE AtlasBoutique SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE AtlasBoutique;
END;

DECLARE @sql NVARCHAR(MAX) = N'
CREATE DATABASE AtlasBoutique
ON PRIMARY
    (NAME = N''AtlasBoutique_primary'', FILENAME = N''' + @data + N'AtlasBoutique_primary.mdf'', SIZE = 16MB, FILEGROWTH = 16MB),
FILEGROUP FG_REF
    (NAME = N''AtlasBoutique_ref'',  FILENAME = N''' + @data + N'AtlasBoutique_ref.ndf'',  SIZE = 32MB,  FILEGROWTH = 32MB),
FILEGROUP FG_DATA
    (NAME = N''AtlasBoutique_data'', FILENAME = N''' + @data + N'AtlasBoutique_data.ndf'', SIZE = 256MB, FILEGROWTH = 64MB),
FILEGROUP FG_HIST
    (NAME = N''AtlasBoutique_hist'', FILENAME = N''' + @data + N'AtlasBoutique_hist.ndf'', SIZE = 128MB, FILEGROWTH = 64MB)
LOG ON
    (NAME = N''AtlasBoutique_log'',  FILENAME = N''' + @log  + N'AtlasBoutique_log.ldf'',  SIZE = 128MB, FILEGROWTH = 64MB)
COLLATE Latin1_General_100_CI_AS;';

EXEC (@sql);
GO

-- Les objets non précisés tombent dans FG_DATA, jamais dans PRIMARY
ALTER DATABASE AtlasBoutique MODIFY FILEGROUP FG_DATA DEFAULT;
ALTER DATABASE AtlasBoutique SET RECOVERY FULL;
ALTER DATABASE AtlasBoutique SET PAGE_VERIFY CHECKSUM;
ALTER DATABASE AtlasBoutique SET QUERY_STORE = ON;
GO

-- Vérification : filegroups, fichiers, options
SELECT fg.name AS filegroup, f.name AS fichier, f.physical_name, f.size * 8 / 1024 AS taille_mo
FROM AtlasBoutique.sys.database_files AS f
LEFT JOIN AtlasBoutique.sys.filegroups AS fg ON fg.data_space_id = f.data_space_id
ORDER BY fg.name;

SELECT name, collation_name, recovery_model_desc, page_verify_option_desc, is_query_store_on
FROM sys.databases
WHERE name = N'AtlasBoutique';
GO
