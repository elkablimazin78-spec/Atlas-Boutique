/* ============================================================================
   T04c_concurrence_session_B.sql : FENÊTRE 2 (session B, le 2e acheteur)
   À lancer APRÈS T04b, dès que la session A affiche « dernier article réservé » (onglet Messages),
   dans les 2 minutes. Elle commande 2 CONC-B (abondant) + 1 CONC-A (le dernier article, réservé par A).
   Résultat attendu :
     - attente_ms : plusieurs secondes (elle attend la fin de la transaction de A) ;
     - erreur 50042 (stock insuffisant) : le dernier article est refusé ;
     - le panier est indivisible : les 2 CONC-B ne sont pas réservés (voir T04d).
   ============================================================================ */
USE AtlasBoutique;
SET NOCOUNT ON;

DECLARE @c INT, @a INT, @pa INT, @pb INT, @cmd BIGINT, @err INT, @msg NVARCHAR(300);
DECLARE @t0 DATETIME2(3), @attente INT;
DECLARE @panier api.type_ligne_panier;

SELECT TOP (1) @c = cl.client_id, @a = ad.adresse_id
FROM dbo.Client AS cl JOIN dbo.Adresse AS ad ON ad.client_id = cl.client_id
WHERE cl.statut_compte = 'Actif' ORDER BY ad.adresse_id;
SELECT @pa = produit_id FROM dbo.Produit WHERE sku = 'CONC-A';
SELECT @pb = produit_id FROM dbo.Produit WHERE sku = 'CONC-B';
INSERT @panier (produit_id, quantite) VALUES (@pb, 2), (@pa, 1);

EXEC sys.sp_set_session_context @key = N'auteur', @value = N'session_B';

SET @t0 = SYSUTCDATETIME();

BEGIN TRY
    EXEC api.usp_creer_commande @c, @a, @a, @panier, @cmd OUTPUT;
    SET @msg = N'réservation ACCEPTÉE : anormal, le dernier article a été vendu deux fois';
END TRY
BEGIN CATCH
    SET @err = ERROR_NUMBER();
    SET @msg = LEFT(ERROR_MESSAGE(), 300);
END CATCH;

SET @attente = DATEDIFF(MILLISECOND, @t0, SYSUTCDATETIME());
SELECT N'Session B' AS session, @err AS erreur, @attente AS attente_ms,
       CASE WHEN @err = 50042 AND @attente >= 2000 THEN N'OK : attente mesurée puis refus'
            WHEN @err = 50042 THEN N'ATTENTE TROP COURTE : la session A avait déjà terminé, relancer T04a, T04b puis T04c'
            ELSE N'ÉCHEC : le dernier article a été vendu deux fois' END AS verdict,
       @msg AS message;
