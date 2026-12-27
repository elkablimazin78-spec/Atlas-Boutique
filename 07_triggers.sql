/* ============================================================================
   07_triggers.sql : 4 triggers ensemblistes (étape 7a)
   Prérequis : 02_tables.sql et 05_fonctions.sql exécutés ; jeu de données 09 chargé AVANT
   (09 insère des commandes directement à leur statut final : si vous devez le rejouer
   plus tard, exécutez d'abord DISABLE TRIGGER ALL ON dbo.Commande ; puis ENABLE).
   Rejouable : oui (CREATE OR ALTER).
   Tous les triggers traitent l'ensemble des lignes de inserted / deleted : aucun curseur,
   aucune variable scalaire alimentée par une seule ligne.

   trg_Produit_historique_prix  (RG-11, RG-24) AFTER UPDATE sur Produit
   trg_Categorie_sans_cycle     (RG-23)        AFTER INSERT, UPDATE sur Categorie
   trg_Commande_creation        (RG-07, RG-16) AFTER INSERT sur Commande
   trg_Commande_statut          (RG-07, RG-16, RG-24) AFTER UPDATE sur Commande

   CHOIX DE CONCEPTION
   1) Historique des prix par trigger. Justification : il s'exécute même pour un UPDATE
      direct, sans passer par une procédure. Alternatives écartées : historisation dans une
      procédure (contournable) ; tables temporelles SYSTEM_VERSIONING (elles historisent
      toutes les colonnes, sans auteur, et la table d'historique serait créée hors du
      modèle validé).
   2) Contrôle des transitions (RG-16) ET historique des statuts dans le trigger ;
      conditions métier qui lisent d'autres tables (RG-15 paiements, RG-17 livraisons) et
      remise en stock dans les procédures. Alternative écartée : tout dans le trigger
      (logique cachée, difficile à tester) ou tout dans les procédures (un UPDATE direct
      contournerait le graphe d'états).
   3) En cas de refus : ROLLBACK TRANSACTION puis THROW. Justification : l'erreur doit
      annuler le changement refusé quel que soit l'appelant. Alternative écartée :
      INSTEAD OF, qui oblige à réécrire soi-même toutes les écritures. Conséquence : les
      tests de refus (étape 8) utilisent une transaction par test ; les procédures
      (étape 7b) vérifient @@TRANCOUNT dans leur CATCH.
   4) Cycle de catégories : parcours récursif des ancêtres, borné par la profondeur.
      Alternative écartée : contrainte CHECK, qui ne voit qu'une ligne à la fois.
   ============================================================================ */
USE AtlasBoutique;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ------------------------------------------------------------ RG-11, RG-24
CREATE OR ALTER TRIGGER dbo.trg_Produit_historique_prix
ON dbo.Produit
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF UPDATE(prix_ht_actuel)
    BEGIN
        DECLARE @auteur NVARCHAR(128) = dbo.fn_auteur();   -- une seule évaluation pour tout le lot

        INSERT dbo.HistoriquePrixProduit (produit_id, ancien_prix_ht, nouveau_prix_ht, auteur)
        SELECT i.produit_id, d.prix_ht_actuel, i.prix_ht_actuel, @auteur
        FROM inserted AS i
        JOIN deleted  AS d ON d.produit_id = i.produit_id
        WHERE i.prix_ht_actuel <> d.prix_ht_actuel;
    END;

    -- date_maj suit les changements de catalogue (pas les variations de stock)
    IF UPDATE(prix_ht_actuel) OR UPDATE(taux_tva_actuel) OR UPDATE(designation)
       OR UPDATE(est_actif) OR UPDATE(categorie_id)
    BEGIN
        UPDATE p SET date_maj = SYSUTCDATETIME()
        FROM dbo.Produit AS p
        JOIN inserted    AS i ON i.produit_id = p.produit_id;
    END;
END;
GO

-- ------------------------------------------------------------ RG-23
CREATE OR ALTER TRIGGER dbo.trg_Categorie_sans_cycle
ON dbo.Categorie
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(parent_categorie_id) RETURN;

    DECLARE @cycles INT;

    -- On remonte la chaîne des parents de chaque catégorie modifiée ; retrouver la catégorie
    -- de départ parmi ses propres ancêtres prouve un cycle (direct ou indirect).
    WITH remontee AS (
        SELECT i.categorie_id AS depart, i.parent_categorie_id AS ancetre, 1 AS profondeur
        FROM inserted AS i
        WHERE i.parent_categorie_id IS NOT NULL
        UNION ALL
        SELECT r.depart, c.parent_categorie_id, r.profondeur + 1
        FROM remontee AS r
        JOIN dbo.Categorie AS c ON c.categorie_id = r.ancetre
        WHERE c.parent_categorie_id IS NOT NULL
          AND r.ancetre <> r.depart          -- cycle trouvé : on ne développe pas plus loin
          AND r.profondeur < 50)             -- garde-fou
    SELECT @cycles = COUNT(*) FROM remontee WHERE ancetre = depart
    OPTION (MAXRECURSION 100);

    IF @cycles > 0
    BEGIN
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW 50023, N'RG-23 : une catégorie ne peut pas être son propre ancêtre (cycle dans l''arborescence).', 1;
    END;
END;
GO

-- ------------------------------------------------------------ RG-07 : trace de création
CREATE OR ALTER TRIGGER dbo.trg_Commande_creation
ON dbo.Commande
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;

    IF EXISTS (SELECT 1 FROM inserted WHERE statut_commande <> 'EnAttente')
    BEGIN
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW 50030, N'RG-16 : une commande est toujours créée au statut EnAttente.', 1;
    END;

    DECLARE @auteur NVARCHAR(128) = dbo.fn_auteur();

    INSERT dbo.HistoriqueStatutCommande (commande_id, ancien_statut, nouveau_statut, auteur, motif)
    SELECT i.commande_id, NULL, i.statut_commande, @auteur, N'Création de la commande'
    FROM inserted AS i;
END;
GO

-- ------------------------------------------------------------ RG-07, RG-16, RG-24 : changements de statut
CREATE OR ALTER TRIGGER dbo.trg_Commande_statut
ON dbo.Commande
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(statut_commande) RETURN;

    -- 1) toute transition absente du graphe est refusée (Expediee -> Annulee, Livree -> *, retours en arrière)
    IF EXISTS (SELECT 1
               FROM inserted AS i
               JOIN deleted  AS d ON d.commande_id = i.commande_id
               WHERE i.statut_commande <> d.statut_commande
                 AND NOT EXISTS (SELECT 1
                                 FROM dbo.fn_transitions_autorisees() AS t
                                 WHERE t.ancien_statut  = d.statut_commande
                                   AND t.nouveau_statut = i.statut_commande))
    BEGIN
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW 50031, N'RG-16 : transition de statut interdite par le graphe des états.', 1;
    END;

    -- 2) chaque changement est historisé : ancien statut, nouveau statut, date, auteur, motif
    DECLARE @auteur NVARCHAR(128) = dbo.fn_auteur();
    DECLARE @motif  NVARCHAR(200) = CONVERT(NVARCHAR(200), SESSION_CONTEXT(N'motif'));

    INSERT dbo.HistoriqueStatutCommande (commande_id, ancien_statut, nouveau_statut, auteur, motif)
    SELECT i.commande_id, d.statut_commande, i.statut_commande, @auteur, @motif
    FROM inserted AS i
    JOIN deleted  AS d ON d.commande_id = i.commande_id
    WHERE i.statut_commande <> d.statut_commande;
END;
GO

-- ------------------------------------------------------------ Vérifications
-- 1) Les 4 triggers sont créés et actifs : 4 lignes attendues
SELECT tr.name AS trigger_name, OBJECT_NAME(tr.parent_id) AS table_name,
       CASE WHEN tr.is_disabled = 0 THEN N'actif' ELSE N'désactivé' END AS etat
FROM sys.triggers AS tr
WHERE tr.parent_class = 1 AND tr.name LIKE N'trg[_]%'
ORDER BY tr.name;
GO

-- 2) Essai de fonctionnement (transaction annulée : la base n'est pas modifiée).
--    Les essais de REFUS (statut interdit, cycle) sont faits à l'étape 8, une transaction par test.
SET NOCOUNT ON;
DECLARE @R TABLE (id INT IDENTITY(1,1), controle NVARCHAR(120), attendu VARCHAR(40), obtenu VARCHAR(60), verdict VARCHAR(6));
DECLARE @k INT, @a INT, @cmd BIGINT;

BEGIN TRY
    BEGIN TRAN;
    EXEC sys.sp_set_session_context @key = N'auteur', @value = N'smoke_test';

    -- RG-11 / RG-24 : 3 prix modifiés par UNE seule instruction => 3 lignes d'historique
    UPDATE dbo.Produit SET prix_ht_actuel = prix_ht_actuel + 1
    WHERE produit_id IN (SELECT TOP (3) produit_id FROM dbo.Produit ORDER BY produit_id);

    SELECT @k = COUNT(*) FROM dbo.HistoriquePrixProduit
    WHERE auteur = N'smoke_test' AND nouveau_prix_ht = ancien_prix_ht + 1;
    INSERT @R VALUES (N'RG-11 : 3 prix modifiés en une requête, 3 lignes d''historique avec auteur du contexte', '3', CONVERT(VARCHAR(60), @k), IIF(@k = 3, 'OK', 'ÉCHEC'));

    -- RG-07 : une commande créée est tracée (ancien statut NULL, nouveau EnAttente)
    SELECT TOP (1) @a = a.adresse_id FROM dbo.Adresse AS a ORDER BY a.adresse_id;
    INSERT dbo.Commande (client_id, adresse_livraison_id, adresse_facturation_id, numero_commande,
                         snap_liv_ligne1, snap_liv_ligne2, snap_liv_code_postal, snap_liv_ville, snap_liv_pays,
                         snap_fact_ligne1, snap_fact_ligne2, snap_fact_code_postal, snap_fact_ville, snap_fact_pays)
    SELECT a.client_id, a.adresse_id, a.adresse_id, 'TRG-SMOKE-01',
           a.ligne1, a.ligne2, a.code_postal, a.ville, a.pays,
           a.ligne1, a.ligne2, a.code_postal, a.ville, a.pays
    FROM dbo.Adresse AS a WHERE a.adresse_id = @a;
    SET @cmd = SCOPE_IDENTITY();

    SELECT @k = COUNT(*) FROM dbo.HistoriqueStatutCommande
    WHERE commande_id = @cmd AND ancien_statut IS NULL AND nouveau_statut = 'EnAttente' AND auteur = N'smoke_test';
    INSERT @R VALUES (N'RG-07 : création de commande tracée (NULL vers EnAttente)', '1', CONVERT(VARCHAR(60), @k), IIF(@k = 1, 'OK', 'ÉCHEC'));

    -- RG-16 / RG-07 : transition autorisée acceptée et tracée
    UPDATE dbo.Commande SET statut_commande = 'Payee' WHERE commande_id = @cmd;
    SELECT @k = COUNT(*) FROM dbo.HistoriqueStatutCommande
    WHERE commande_id = @cmd AND ancien_statut = 'EnAttente' AND nouveau_statut = 'Payee' AND auteur = N'smoke_test';
    INSERT @R VALUES (N'RG-16 : EnAttente vers Payee acceptée et tracée', '1', CONVERT(VARCHAR(60), @k), IIF(@k = 1, 'OK', 'ÉCHEC'));

    SELECT @k = COUNT(*) FROM dbo.HistoriqueStatutCommande WHERE commande_id = @cmd;
    INSERT @R VALUES (N'RG-07 : 2 lignes d''historique pour la commande de test', '2', CONVERT(VARCHAR(60), @k), IIF(@k = 2, 'OK', 'ÉCHEC'));

    ROLLBACK TRAN;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN;
    INSERT @R VALUES (N'Erreur pendant l''essai', 'aucune', LEFT(CONCAT(ERROR_NUMBER(), N' : ', ERROR_MESSAGE()), 60), 'ÉCHEC');
END CATCH;
EXEC sys.sp_set_session_context @key = N'auteur', @value = NULL;

SELECT id, controle, attendu, obtenu, verdict FROM @R ORDER BY id;
SELECT COUNT(*) AS nb_tests, SUM(IIF(verdict = 'OK', 1, 0)) AS nb_ok, SUM(IIF(verdict = 'OK', 0, 1)) AS nb_echecs FROM @R;
GO
