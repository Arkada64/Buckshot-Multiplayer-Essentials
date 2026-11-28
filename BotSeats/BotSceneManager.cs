using Fusion;
using UnityEngine;
using UnityEngine.SceneManagement;

namespace BotSeats
{
    /// <summary>
    /// Scene manager for bot peers. Every client runner loads the scenes the host loads, and all of
    /// them share this one Unity process - so a bot peer loading MultiplayerMain puts a second copy
    /// of the whole room, its cameras, managers and item grids into the host's world.
    ///
    /// This acknowledges every scene operation immediately without touching UnityEngine, which keeps
    /// Fusion's scene bookkeeping happy while the host stays the only peer with a real scene.
    /// </summary>
    internal sealed class BotSceneManager : INetworkSceneManager
    {
        public bool IsBusy => false;

        public Scene MainRunnerScene => SceneManager.GetActiveScene();

        public void Initialize(NetworkRunner runner)
        {
        }

        public void Shutdown()
        {
        }

        public bool IsRunnerScene(Scene scene)
        {
            return true;
        }

        public bool TryGetPhysicsScene2D(out PhysicsScene2D scene2D)
        {
            scene2D = Physics2D.defaultPhysicsScene;
            return true;
        }

        public bool TryGetPhysicsScene3D(out PhysicsScene scene3D)
        {
            scene3D = Physics.defaultPhysicsScene;
            return true;
        }

        public void MakeDontDestroyOnLoad(GameObject obj)
        {
            Object.DontDestroyOnLoad(obj);
        }

        public bool MoveGameObjectToScene(GameObject gameObject, SceneRef sceneRef)
        {
            return false;
        }

        public NetworkSceneAsyncOp LoadScene(SceneRef sceneRef, NetworkLoadSceneParameters parameters)
        {
            return NetworkSceneAsyncOp.FromCompleted(sceneRef);
        }

        public NetworkSceneAsyncOp UnloadScene(SceneRef sceneRef)
        {
            return NetworkSceneAsyncOp.FromCompleted(sceneRef);
        }

        public SceneRef GetSceneRef(GameObject gameObject)
        {
            return SceneRef.None;
        }

        public SceneRef GetSceneRef(string sceneNameOrPath)
        {
            if (string.IsNullOrEmpty(sceneNameOrPath))
            {
                return SceneRef.None;
            }

            int buildIndex = SceneUtility.GetBuildIndexByScenePath(sceneNameOrPath);
            return buildIndex >= 0 ? SceneRef.FromIndex(buildIndex) : SceneRef.FromPath(sceneNameOrPath);
        }

        public bool OnSceneInfoChanged(NetworkSceneInfo sceneInfo, NetworkSceneInfoChangeSource changeSource)
        {
            // Let Fusion drive the load/unload; they complete instantly above.
            return false;
        }
    }
}
