// Each preview fetches the bytes through Storage's current access policy.
window.loadListingPhoto = async function loadListingPhoto(image, client, objectPath) {
  let data;
  try {
    const result = await client.storage.from('listing-photos').download(objectPath);
    if (result.error || !result.data || !image.isConnected) return false;
    data = result.data;
  } catch {
    return false;
  }

  const url = URL.createObjectURL(data);
  const release = () => {
    URL.revokeObjectURL(url);
    image.removeEventListener('load', release);
    image.removeEventListener('error', release);
  };
  image.addEventListener('load', release);
  image.addEventListener('error', release);
  image.src = url;
  return true;
};
