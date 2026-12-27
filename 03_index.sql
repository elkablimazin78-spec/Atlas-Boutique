/* ============================================================================
   03_index.sql : index sur les clés étrangères (MPD, livrable 2)
   Prérequis : 02_tables.sql exécuté.
   Rejouable : oui (DROP INDEX IF EXISTS puis CREATE).
   Règle du sujet : toutes les clés étrangères sont indexées. SQL Server ne crée
   pas d'index automatiquement sur une FK : sans index, chaque jointure et chaque
   suppression côté parent parcourt toute la table enfant.
   Chaque index est placé dans le filegroup de sa table.
   Remarque : commande_id de LigneCommande est déjà couvert par l'index de
   UQ_LigneCmd_cmd_prod (commande_id, produit_id) ; seul produit_id est à indexer.
   Les index de performance (requêtes analytiques) sont ajoutés plus tard, dans
   11_optimisations.sql, avec mesure avant et après.
   ============================================================================ */
USE AtlasBoutique;
GO
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;

-- ------------------------------------------------------------ FG_REF
DROP INDEX IF EXISTS IX_Adresse_client     ON dbo.Adresse;
DROP INDEX IF EXISTS IX_Categorie_parent   ON dbo.Categorie;
DROP INDEX IF EXISTS IX_Produit_categorie  ON dbo.Produit;
CREATE NONCLUSTERED INDEX IX_Adresse_client    ON dbo.Adresse   (client_id)            ON FG_REF;
CREATE NONCLUSTERED INDEX IX_Categorie_parent  ON dbo.Categorie (parent_categorie_id)  ON FG_REF;
CREATE NONCLUSTERED INDEX IX_Produit_categorie ON dbo.Produit   (categorie_id)         ON FG_REF;

-- ------------------------------------------------------------ FG_DATA
DROP INDEX IF EXISTS IX_Commande_client          ON dbo.Commande;
DROP INDEX IF EXISTS IX_Commande_adr_livraison   ON dbo.Commande;
DROP INDEX IF EXISTS IX_Commande_adr_facturation ON dbo.Commande;
DROP INDEX IF EXISTS IX_LigneCmd_produit         ON dbo.LigneCommande;
DROP INDEX IF EXISTS IX_Paiement_commande        ON dbo.Paiement;
DROP INDEX IF EXISTS IX_Livraison_commande       ON dbo.Livraison;
CREATE NONCLUSTERED INDEX IX_Commande_client          ON dbo.Commande      (client_id)              ON FG_DATA;
CREATE NONCLUSTERED INDEX IX_Commande_adr_livraison   ON dbo.Commande      (adresse_livraison_id)   ON FG_DATA;
CREATE NONCLUSTERED INDEX IX_Commande_adr_facturation ON dbo.Commande      (adresse_facturation_id) ON FG_DATA;
CREATE NONCLUSTERED INDEX IX_LigneCmd_produit         ON dbo.LigneCommande (produit_id)             ON FG_DATA;
CREATE NONCLUSTERED INDEX IX_Paiement_commande        ON dbo.Paiement      (commande_id)            ON FG_DATA;
CREATE NONCLUSTERED INDEX IX_Livraison_commande       ON dbo.Livraison     (commande_id)            ON FG_DATA;

-- ------------------------------------------------------------ FG_HIST
DROP INDEX IF EXISTS IX_HistPrix_produit    ON dbo.HistoriquePrixProduit;
DROP INDEX IF EXISTS IX_HistStatut_commande ON dbo.HistoriqueStatutCommande;
DROP INDEX IF EXISTS IX_Mvt_produit         ON dbo.MouvementStock;
DROP INDEX IF EXISTS IX_Mvt_commande        ON dbo.MouvementStock;
CREATE NONCLUSTERED INDEX IX_HistPrix_produit    ON dbo.HistoriquePrixProduit      (produit_id)  ON FG_HIST;
CREATE NONCLUSTERED INDEX IX_HistStatut_commande ON dbo.HistoriqueStatutCommande   (commande_id) ON FG_HIST;
CREATE NONCLUSTERED INDEX IX_Mvt_produit         ON dbo.MouvementStock             (produit_id)  ON FG_HIST;
CREATE NONCLUSTERED INDEX IX_Mvt_commande        ON dbo.MouvementStock             (commande_id) ON FG_HIST;
GO

-- ------------------------------------------------------------ Vérifications
-- 1) Clés étrangères dont la 1re colonne n'est la tête d'aucun index : doit renvoyer 0 ligne
SELECT fk.name AS fk_sans_index, OBJECT_NAME(fk.parent_object_id) AS table_name
FROM sys.foreign_keys AS fk
JOIN sys.foreign_key_columns AS fkc
     ON fkc.constraint_object_id = fk.object_id AND fkc.constraint_column_id = 1
WHERE NOT EXISTS (SELECT 1
                  FROM sys.index_columns AS ic
                  WHERE ic.object_id = fkc.parent_object_id
                    AND ic.column_id = fkc.parent_column_id
                    AND ic.key_ordinal = 1
                    AND ic.is_included_column = 0);

-- 2) Index créés par ce script et leur filegroup : 13 lignes attendues
SELECT OBJECT_NAME(i.object_id) AS table_name, i.name AS index_name, ds.name AS filegroup
FROM sys.indexes AS i
JOIN sys.data_spaces AS ds ON ds.data_space_id = i.data_space_id
WHERE i.name LIKE N'IX[_]%' AND OBJECTPROPERTY(i.object_id, 'IsUserTable') = 1
ORDER BY ds.name, table_name, i.name;
GO
