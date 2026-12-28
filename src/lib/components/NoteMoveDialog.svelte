<script lang="ts">
	// "Move to…" for a note or folder of the tree: offers every place it isn't in already.
	import MoveToDialog from '#lib/components/MoveToDialog.svelte';
	import { folderPath, moveTargets, targetFolderId, type DragItem, type FolderTree } from '#lib/folders.js';

	let { item, name, tree, onpick, onclose }: {
		item: DragItem;
		name: string;
		tree: FolderTree;
		onpick: (folderId: number | null) => void;
		onclose: () => void;
	} = $props();

	/** Where the item being moved lives now (root for none or an unknown folder). */
	const from = $derived.by(() => {
		const id = item.kind === 'note' ? item.folderId : item.parentId;
		return id !== null && tree.byId.has(id) ? id : null;
	});
	const targets = $derived(
		moveTargets(tree, item.kind === 'folder' ? item.id : null).filter((t) => targetFolderId(String(t.value)) !== from)
	);
</script>

<MoveToDialog {name} location={from === null ? '' : folderPath(tree.byId, from)} {targets} {onpick} {onclose} />
