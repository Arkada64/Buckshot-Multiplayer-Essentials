using UnityEngine;
using UnityEngine.UI;
using _2AwesomeStudio.Buckshot.Multiplayer;

namespace BotSeats
{
    /// <summary>
    /// A host-only button in the lobby, so bots are added from the lobby instead of a hotkey and
    /// without rebuilding the lobby.
    /// </summary>
    internal static class LobbyBotButton
    {
        private static GameObject _root;
        private static Text _label;
        private static string _labelText;
        private static float _unwantedSince = -1f;

        internal static void Tick()
        {
            bool wanted = MPState.IsMultiplayer && MPState.IsServer && !MPState.IsInGameplayScene;

            if (!wanted)
            {
                // Rebuild only after a real absence: a single frame where the state flags flip would
                // otherwise hide the button and pop it back, which looks like the lobby refreshing.
                if (_root != null)
                {
                    if (_unwantedSince < 0f)
                    {
                        _unwantedSince = UnityEngine.Time.realtimeSinceStartup;
                    }
                    else if (UnityEngine.Time.realtimeSinceStartup - _unwantedSince > 1.5f)
                    {
                        Destroy();
                    }
                }

                return;
            }

            _unwantedSince = -1f;

            if (_root == null)
            {
                Create();
            }

            if (_root == null)
            {
                return;
            }

            bool hasBots = BotSeatsPlugin.Seats != null && BotSeatsPlugin.Seats.Seats.Count > 0;
            string text = hasBots ? "REMOVE BOTS" : "ADD BOTS";
            if (_label != null && _labelText != text)
            {
                _label.text = text;
                _labelText = text;
            }
        }

        private static void Create()
        {
            try
            {
                _root = new GameObject("BotSeatsCanvas", typeof(Canvas), typeof(CanvasScaler), typeof(GraphicRaycaster));

                var canvas = _root.GetComponent<Canvas>();
                canvas.renderMode = RenderMode.ScreenSpaceOverlay;
                canvas.sortingOrder = 100;

                var scaler = _root.GetComponent<CanvasScaler>();
                scaler.uiScaleMode = CanvasScaler.ScaleMode.ConstantPixelSize;

                var buttonGo = new GameObject("AddBots", typeof(RectTransform), typeof(Image), typeof(Button));
                buttonGo.transform.SetParent(_root.transform, false);

                // Top-left: the lobby's own start/continue controls live on the other side, and an
                // overlay button parked over them would swallow their clicks.
                var rect = (RectTransform)buttonGo.transform;
                rect.anchorMin = new Vector2(0f, 1f);
                rect.anchorMax = new Vector2(0f, 1f);
                rect.pivot = new Vector2(0f, 1f);
                rect.anchoredPosition = new Vector2(40f, -40f);
                rect.sizeDelta = new Vector2(250f, 64f);

                buttonGo.GetComponent<Image>().color = new Color(0.09f, 0.09f, 0.09f, 0.92f);

                var labelGo = new GameObject("Label", typeof(RectTransform), typeof(Text));
                labelGo.transform.SetParent(buttonGo.transform, false);
                var labelRect = (RectTransform)labelGo.transform;
                labelRect.anchorMin = Vector2.zero;
                labelRect.anchorMax = Vector2.one;
                labelRect.offsetMin = Vector2.zero;
                labelRect.offsetMax = Vector2.zero;

                _label = labelGo.GetComponent<Text>();
                _label.font = LoadFont();
                _label.fontSize = 26;
                _label.alignment = TextAnchor.MiddleCenter;
                _label.color = Color.white;
                _label.raycastTarget = false;
                _label.text = "ADD BOTS";
                _labelText = "ADD BOTS";

                buttonGo.GetComponent<Button>().onClick.AddListener(OnClick);

                BotSeatsPlugin.L.LogInfo("[lobby] bot button created");
            }
            catch (System.Exception e)
            {
                BotSeatsPlugin.L.LogWarning("[lobby] button creation failed: " + e);
                Destroy();
            }
        }

        private static Font LoadFont()
        {
            Font font = null;
            try
            {
                font = Resources.GetBuiltinResource<Font>("LegacyRuntime.ttf");
            }
            catch (System.Exception)
            {
            }

            if (font == null)
            {
                try
                {
                    font = Resources.GetBuiltinResource<Font>("Arial.ttf");
                }
                catch (System.Exception)
                {
                }
            }

            return font;
        }

        private static void OnClick()
        {
            if (BotSeatsPlugin.Seats == null)
            {
                return;
            }

            if (BotSeatsPlugin.Seats.Seats.Count > 0)
            {
                BotSeatsPlugin.L.LogInfo("[lobby] button: removing bots");
                BotSeatsPlugin.Seats.DisconnectAll();
                return;
            }

            BotSeatsPlugin.L.LogInfo("[lobby] button: adding bots");
            BotSeatsPlugin.Seats.FillEmptySeats(BotSeatsPlugin.MaxBots.Value, BotSeatsPlugin.ReserveSeats.Value);
        }

        private static void Destroy()
        {
            if (_root != null)
            {
                Object.Destroy(_root);
            }

            _root = null;
            _label = null;
            _labelText = null;
            _unwantedSince = -1f;
        }
    }
}
