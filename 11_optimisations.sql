/* ============================================================================
   11_optimisations.sql : 4 optimisations mesurées (étape 9)
   Prérequis : 02_tables, 03_index, 09_jeu_de_donnees (100 000 commandes, 344 893 lignes) chargés.
   Méthode, pour CHAQUE optimisation : mesure AVANT -> UNE seule modification -> mesure APRÈS.
   Mesure : lectures logiques de la requête (sys.dm_exec_requests.logical_reads, indépendantes du cache),
   durée, valeur calculée (elle doit être IDENTIQUE avant / après) et plan d'exécution réel (opérateurs
   et index utilisés, lus dans le plan en cache). Chaque requête est exécutée 2 fois : la 1re compile et
   met en cache, la 2nde est mesurée. Rejouable : l'état initial est restauré au début du script.

   OPTIMISATION 1 : IX_Commande_date (date_commande) INCLUDE (statut_commande)
     Requête : commandes non annulées des 3 derniers mois complets (famille des requêtes de CA par période :
     Q12, Q20, Q22, Q25). Avant : parcours complet de l'index cluster PK_Commande (lignes larges, à cause des
     deux instantanés d'adresse). Après : Index Seek sur un index étroit qui couvre la requête.
     Alternatives écartées : index cluster sur date_commande (change la clé de cluster recopiée dans tous
     les index non clusterisés et perd l'insertion séquentielle sur l'IDENTITY) ; index columnstore
     (maintenance et surcoût d'écriture disproportionnés à ce volume) ; partitionnement par mois (complexité).
     Coût : un index de plus à maintenir à chaque INSERT de commande (taille relevée en fin de script).
   OPTIMISATION 2 : IX_Commande_client devient (client_id, date_commande), par DROP_EXISTING
     Requête : date de dernière commande par client, clients inactifs depuis 6 mois (Q08, relances).
     L'index reste l'index de la clé étrangère client_id (exigence « FK indexées ») ; on ne crée donc pas
     d'index redondant. Alternatives écartées : second index (client_id, date_commande) à côté de l'ancien
     (redondant, double coût d'écriture) ; vue indexée avec MAX (MAX est interdit dans une vue indexée).
   OPTIMISATION 3 : IX_LigneCmd_produit (produit_id) INCLUDE (quantite, montant_ttc)
     Requête : quantités vendues du produit le plus vendu (fiche produit, classements Q22 et Q23).
     Avant : le moteur lit toute la table (l'index ne contient pas la quantité). Après : Index Seek couvrant.
     Alternatives écartées : INCLUDE sur UQ_LigneCmd_cmd_prod (une contrainte UNIQUE n'accepte pas INCLUDE) ;
     vue indexée des ventes par produit (chaque ligne de commande mettrait à jour la ligne agrégée du
     produit : verrou chaud sur les produits très demandés, contraire à l'objectif de RG-06).
   OPTIMISATION 4 : réécriture d'un prédicat non sargable (aucun DDL)
     Requête : commandes non annulées du dernier mois complet. Avant : WHERE YEAR(date_commande) = y AND
     MONTH(date_commande) = m (fonction appliquée à la colonne : impossible de chercher dans l'index, on le
     parcourt en entier). Après : plage date_commande >= début AND date_commande < fin (Index Seek sur
     IX_Commande_date créé à l'optimisation 1, dont celle-ci dépend).
     Alternatives écartées : colonne calculée persistée annee_mois et indexée (colonne de plus à maintenir
     pour un gain identique) ; laisser YEAR() et compter sur l'optimiseur (il ne sait pas l'inverser).
   ============================================================================ */
USE AtlasBoutique;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- Aide de mesure (supprimée en fin de script)
CREATE OR ALTER PROCEDURE dbo.usp_opt_mesurer
    @opt TINYINT, @etat VARCHAR(5), @sql NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @sink TABLE (v BIGINT);
    DECLARE @r0 BIGINT, @r1 BIGINT, @t0 DATETIME2(7), @ms DECIMAL(10,1), @res BIGINT;
    DECLARE @x NVARCHAR(MAX), @ops NVARCHAR(200), @idx NVARCHAR(400) = N'', @pos INT = 1, @fin INT, @nom NVARCHAR(128);

    INSERT @sink EXEC sys.sp_executesql @sql;          -- 1re exécution : compilation et mise en cache du plan
    DELETE @sink;

    SELECT @r0 = logical_reads FROM sys.dm_exec_requests WHERE session_id = @@SPID;
    SET @t0 = SYSUTCDATETIME();
    INSERT @sink EXEC sys.sp_executesql @sql;          -- exécution mesurée
    SET @ms = DATEDIFF(MICROSECOND, @t0, SYSUTCDATETIME()) / 1000.0;
    SELECT @r1 = logical_reads FROM sys.dm_exec_requests WHERE session_id = @@SPID;
    SELECT TOP (1) @res = v FROM @sink;

    -- plan d'exécution réel en cache
    SELECT TOP (1) @x = CAST(qp.query_plan AS NVARCHAR(MAX))
    FROM sys.dm_exec_query_stats AS qs
    CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) AS st
    CROSS APPLY sys.dm_exec_query_plan(qs.plan_handle) AS qp
    WHERE st.text = @sql
    ORDER BY qs.last_execution_time DESC;

    IF @x IS NOT NULL
    BEGIN
        SET @ops = CONCAT_WS(N', ',
            IIF(CHARINDEX(N'PhysicalOp="Clustered Index Scan"', @x) > 0, N'Clustered Index Scan', NULL),
            IIF(CHARINDEX(N'PhysicalOp="Index Scan"', @x) > 0, N'Index Scan', NULL),
            IIF(CHARINDEX(N'PhysicalOp="Clustered Index Seek"', @x) > 0, N'Clustered Index Seek', NULL),
            IIF(CHARINDEX(N'PhysicalOp="Index Seek"', @x) > 0, N'Index Seek', NULL),
            IIF(CHARINDEX(N'Lookup="1"', @x) > 0 OR CHARINDEX(N'Lookup="true"', @x) > 0, N'Key Lookup', NULL));

        WHILE 1 = 1                                     -- noms des index lus dans le plan
        BEGIN
            SET @pos = CHARINDEX(N'Index="[', @x, @pos);
            IF @pos = 0 BREAK;
            SET @pos = @pos + 8;
            SET @fin = CHARINDEX(N']', @x, @pos);
            SET @nom = SUBSTRING(@x, @pos, @fin - @pos);
            IF CHARINDEX(@nom + N' ', @idx + N' ') = 0 SET @idx = CONCAT(@idx, @nom, N' ');
        END;
    END;

    INSERT #mesures (opt, etat, lectures, duree_ms, resultat, operateurs, index_utilises)
    VALUES (@opt, @etat, @r1 - @r0, @ms, @res, @ops, RTRIM(@idx));
END;
GO

SET NOCOUNT ON;
DROP TABLE IF EXISTS #mesures;
CREATE TABLE #mesures (opt TINYINT, etat VARCHAR(5), lectures BIGINT, duree_ms DECIMAL(10,1),
                       resultat BIGINT, operateurs NVARCHAR(200), index_utilises NVARCHAR(400));

DECLARE @d0 DATE = DATEFROMPARTS(YEAR(SYSUTCDATETIME()), MONTH(SYSUTCDATETIME()), 1);   -- 1er jour du mois courant
DECLARE @debut3 DATE = DATEADD(MONTH, -3, @d0);                                         -- 3 derniers mois complets
DECLARE @m1 DATE = DATEADD(MONTH, -1, @d0);                                             -- dernier mois complet
DECLARE @prod INT, @q NVARCHAR(MAX);

-- ------------------------------------------------------------ état initial (celui de 03_index.sql)
DROP INDEX IF EXISTS IX_Commande_date   ON dbo.Commande;
DROP INDEX IF EXISTS IX_Commande_client ON dbo.Commande;
DROP INDEX IF EXISTS IX_LigneCmd_produit ON dbo.LigneCommande;
CREATE NONCLUSTERED INDEX IX_Commande_client  ON dbo.Commande      (client_id)  ON FG_DATA;
CREATE NONCLUSTERED INDEX IX_LigneCmd_produit ON dbo.LigneCommande (produit_id) ON FG_DATA;
UPDATE STATISTICS dbo.Commande WITH FULLSCAN;
UPDATE STATISTICS dbo.LigneCommande WITH FULLSCAN;
SELECT TOP (1) @prod = produit_id FROM dbo.LigneCommande GROUP BY produit_id ORDER BY COUNT_BIG(*) DESC;

-- ------------------------------------------------------------ OPTIMISATION 1
SET @q = CONCAT(N'SELECT COUNT_BIG(*) FROM dbo.Commande WHERE date_commande >= ''', CONVERT(CHAR(10), @debut3, 23),
                N''' AND date_commande < ''', CONVERT(CHAR(10), @d0, 23), N''' AND statut_commande <> ''Annulee'';');
EXEC dbo.usp_opt_mesurer 1, 'avant', @q;
CREATE NONCLUSTERED INDEX IX_Commande_date ON dbo.Commande (date_commande) INCLUDE (statut_commande) ON FG_DATA;
EXEC dbo.usp_opt_mesurer 1, 'apres', @q;

-- ------------------------------------------------------------ OPTIMISATION 2
SET @q = N'SELECT COUNT_BIG(*) FROM (SELECT client_id FROM dbo.Commande GROUP BY client_id HAVING MAX(date_commande) < DATEADD(MONTH, -6, SYSUTCDATETIME())) AS t;';
EXEC dbo.usp_opt_mesurer 2, 'avant', @q;
CREATE NONCLUSTERED INDEX IX_Commande_client ON dbo.Commande (client_id, date_commande) WITH (DROP_EXISTING = ON) ON FG_DATA;
EXEC dbo.usp_opt_mesurer 2, 'apres', @q;

-- ------------------------------------------------------------ OPTIMISATION 3
SET @q = CONCAT(N'SELECT CONVERT(BIGINT, SUM(quantite)) FROM dbo.LigneCommande WHERE produit_id = ', CONVERT(VARCHAR(12), @prod), N';');
EXEC dbo.usp_opt_mesurer 3, 'avant', @q;
CREATE NONCLUSTERED INDEX IX_LigneCmd_produit ON dbo.LigneCommande (produit_id) INCLUDE (quantite, montant_ttc) WITH (DROP_EXISTING = ON) ON FG_DATA;
EXEC dbo.usp_opt_mesurer 3, 'apres', @q;

-- ------------------------------------------------------------ OPTIMISATION 4 (réécriture, sans DDL)
SET @q = CONCAT(N'SELECT COUNT_BIG(*) FROM dbo.Commande WHERE YEAR(date_commande) = ', YEAR(@m1),
                N' AND MONTH(date_commande) = ', MONTH(@m1), N' AND statut_commande <> ''Annulee'';');
EXEC dbo.usp_opt_mesurer 4, 'avant', @q;
SET @q = CONCAT(N'SELECT COUNT_BIG(*) FROM dbo.Commande WHERE date_commande >= ''', CONVERT(CHAR(10), @m1, 23),
                N''' AND date_commande < ''', CONVERT(CHAR(10), @d0, 23), N''' AND statut_commande <> ''Annulee'';');
EXEC dbo.usp_opt_mesurer 4, 'apres', @q;

-- ------------------------------------------------------------ Résultats
-- 1) lectures logiques, durée et valeur calculée avant / après (meme_resultat doit valoir oui)
SELECT a.opt AS optimisation, o.libelle,
       a.lectures AS lectures_avant, p.lectures AS lectures_apres,
       CONVERT(DECIMAL(10,1), 1.0 * a.lectures / NULLIF(p.lectures, 0)) AS gain_lectures,
       a.duree_ms AS ms_avant, p.duree_ms AS ms_apres,
       a.resultat AS resultat_avant, p.resultat AS resultat_apres,
       IIF(a.resultat = p.resultat, N'oui', N'NON') AS meme_resultat
FROM #mesures AS a
JOIN #mesures AS p ON p.opt = a.opt AND p.etat = 'apres'
JOIN (VALUES (1, N'Plage de dates sur Commande : IX_Commande_date'),
             (2, N'Dernière commande par client : IX_Commande_client (client_id, date)'),
             (3, N'Ventes d''un produit : IX_LigneCmd_produit INCLUDE'),
             (4, N'Prédicat sargable : YEAR/MONTH remplacés par une plage')) AS o (opt, libelle) ON o.opt = a.opt
WHERE a.etat = 'avant'
ORDER BY a.opt;

-- 2) plans d'exécution : opérateurs et index utilisés
SELECT opt AS optimisation, etat, operateurs, index_utilises FROM #mesures ORDER BY opt, etat DESC;

-- 3) coût en espace des index concernés
SELECT OBJECT_NAME(i.object_id) AS table_name, i.name AS index_name,
       SUM(ps.used_page_count) AS pages, CONVERT(DECIMAL(8,2), SUM(ps.used_page_count) * 8 / 1024.0) AS mo
FROM sys.indexes AS i
JOIN sys.dm_db_partition_stats AS ps ON ps.object_id = i.object_id AND ps.index_id = i.index_id
WHERE i.name IN (N'PK_Commande', N'IX_Commande_date', N'IX_Commande_client', N'PK_LigneCommande', N'IX_LigneCmd_produit')
GROUP BY i.object_id, i.name
ORDER BY table_name, index_name;
GO

DROP TABLE IF EXISTS #mesures;
DROP PROCEDURE IF EXISTS dbo.usp_opt_mesurer;
GO
