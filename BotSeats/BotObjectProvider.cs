using Fusion;

namespace BotSeats
{
    /// <summary>
    /// A bot client is a puppet: the host owns and simulates every object for it, so the bot's own
    /// runner never needs a local copy. Instantiating one would place a second avatar, nametag,
    /// camera and item grid in the same Unity world - which is exactly what made the host's view
    /// unreadable and slow.
    ///
    /// Returning Ignore tells Fusion to skip the spawn on this peer instead of failing the object.
    /// </summary>
    internal sealed class BotObjectProvider : INetworkObjectProvider
    {
        public NetworkPrefabId GetPrefabId(NetworkRunner runner, NetworkObjectGuid prefabGuid)
        {
            return runner.Prefabs.GetId(prefabGuid);
        }

        public NetworkObjectAcquireResult AcquirePrefabInstance(NetworkRunner runner, in NetworkPrefabAcquireContext context, out NetworkObject result)
        {
            result = null;
            return NetworkObjectAcquireResult.Ignore;
        }

        public void ReleaseInstance(NetworkRunner runner, in NetworkObjectReleaseContext context)
        {
        }

        public void Initialize(NetworkRunner networkRunner)
        {
        }

        public void Shutdown(NetworkRunner networkRunner)
        {
        }
    }
}
